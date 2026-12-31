import XCTest
@testable import UTUVOTypeApp

/// 兩個獨立的xctest程序共用父程序建立的suite與資料夾。只協調時序，不改讀寫值。
private struct HintPeer {
    let root: URL
    let id: String

    func file(_ phase: String, peer: String? = nil) -> URL {
        root.appendingPathComponent("\(phase)-\(peer ?? id)")
    }

    func rendezvous(_ phase: String) throws {
        try Data().write(to: file(phase), options: .atomic)
        let other = id == "A" ? "B" : "A"
        let deadline = ContinuousClock.now + .seconds(10)
        while !FileManager.default.fileExists(atPath: file(phase, peer: other).path) {
            // 搶不到提示的程序不會寫設定，完成失敗處理後就能放行另一邊。
            if phase == "writing", FileManager.default.fileExists(atPath: file("done", peer: other).path) { return }
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }

    struct Result: Codable {
        let pid: Int32
        let hints: Int
        let primaryFailures: Int
        let otherHosts: Int
        let setting: String
    }
}

/// 在真正寫回前暫停，讓兩邊都能走到舊版的「讀完待提示、還沒清掉」時點。
private final class HintDefaults: UserDefaults {
    var beforeFirstClear: (() throws -> Void)?
    var afterPendingRead: (() -> Void)?

    override func bool(forKey defaultName: String) -> Bool {
        let value = super.bool(forKey: defaultName)
        if value, defaultName == AppPreferences.Keys.cleanupFallbackPromptPending, let afterPendingRead {
            self.afterPendingRead = nil
            afterPendingRead()
        }
        return value
    }

    override func set(_ value: Bool, forKey defaultName: String) {
        if !value, defaultName == AppPreferences.Keys.cleanupFallbackPromptPending, let beforeFirstClear {
            self.beforeFirstClear = nil
            XCTAssertNoThrow(try beforeFirstClear())
        }
        super.set(value, forKey: defaultName)
    }
}

extension BackupFallbackDefaultTests {
    func testReopeningSettingsCannotRestoreAlreadyClaimedHint() throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }
        context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
        let original = AppPreferences(isolation: context)
        XCTAssertTrue(original.hasDiskFallbackPromptPending())

        let root = context.applicationSupportDirectory.deletingLastPathComponent()
        let defaults = try XCTUnwrap(HintDefaults(suiteName: context.suiteName))
        let other = try IsolatedContext.joiningTestRoot(root, defaults: defaults)
        // 第二份剛讀到true，第一份這時領走提示。第二份不得在初始化尾端把舊值寫回。
        defaults.afterPendingRead = { XCTAssertTrue(original.consumeDiskFallbackPromptIfEligible()) }
        let reopened = AppPreferences(isolation: other)
        XCTAssertNil(defaults.afterPendingRead)
        XCTAssertFalse(reopened.hasDiskFallbackPromptPending())
        XCTAssertFalse(reopened.consumeDiskFallbackPromptIfEligible())
        XCTAssertEqual(original.latestDiskFallbackSetting(), "off")
    }

    func testSimultaneousProcessesClaimExactlyOneInlineHint() async throws {
        let env = ProcessInfo.processInfo.environment
        if let id = env["TYPE_HINT_PEER"] {
            let root = URL(fileURLWithPath: try XCTUnwrap(env["TYPE_HINT_ROOT"]), isDirectory: true)
            try await runHintPeer(HintPeer(root: root, id: id))
            return
        }

        let context = try IsolatedContext.make()
        defer { context.tearDown() }
        context.userDefaults.set(AppLanguageChoice.traditionalChinese.rawValue, forKey: AppPreferences.Keys.appLanguage)
        let prefs = AppPreferences(isolation: context)
        prefs.cloudASREnabled = true
        prefs.cloudASRProvider = .openai
        prefs.cleanupEnabled = false
        XCTAssertTrue(context.userDefaults.synchronize())
        XCTAssertTrue(prefs.hasDiskFallbackPromptPending())

        let root = context.applicationSupportDirectory.deletingLastPathComponent()
        let peers = ["A", "B"].map { HintPeer(root: root, id: $0) }
        let selector = NSStringFromClass(BackupFallbackDefaultTests.self) + "/" + #function.dropLast(2)
        var children: [Process] = []
        defer {
            for child in children where child.isRunning {
                child.terminate()
                child.waitUntilExit()
            }
        }
        for peer in peers {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
            child.arguments = ["-n", "19", "/usr/bin/xcrun", "xctest", "-XCTest", String(selector),
                               Bundle(for: BackupFallbackDefaultTests.self).bundlePath]
            child.environment = env.merging(["TYPE_HINT_ROOT": root.path, "TYPE_HINT_PEER": peer.id]) { _, new in new }
            child.standardOutput = FileHandle.nullDevice
            child.standardError = Pipe()
            try child.run()
            children.append(child)
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while children.contains(where: \.isRunning) {
            guard ContinuousClock.now < deadline else { return XCTFail("雙程序未在時限內結束") }
            try await Task.sleep(for: .milliseconds(10))
        }
        for child in children where child.terminationStatus != 0 {
            let data = (child.standardError as? Pipe)?.fileHandleForReading.readDataToEndOfFile() ?? Data()
            XCTFail(String(decoding: data, as: UTF8.self))
        }
        let results = try peers.map { try JSONDecoder().decode(HintPeer.Result.self, from: Data(contentsOf: $0.file("done"))) }
        XCTAssertEqual(Set(results.map(\.pid)).count, 2)
        XCTAssertFalse(results.contains { $0.pid == ProcessInfo.processInfo.processIdentifier })
        XCTAssertEqual(results.map(\.primaryFailures), [1, 1])
        XCTAssertEqual(results.map(\.otherHosts), [0, 0])
        XCTAssertEqual(results.map(\.setting), ["off", "off"])
        XCTAssertEqual(results.map(\.hints).sorted(), [0, 1])
        XCTAssertEqual(prefs.latestDiskFallbackSetting(), "off")
        XCTAssertEqual(context.userDefaults.string(forKey: AppPreferences.Keys.cleanupFallbackProvider), "off")
        XCTAssertFalse(context.userDefaults.bool(forKey: AppPreferences.Keys.cleanupFallbackExplicitlySet))
        XCTAssertFalse(context.userDefaults.bool(forKey: AppPreferences.Keys.cleanupFallbackPromptPending))
        print("雙程序PID=\(results.map(\.pid)) 主服務503=\(results.map(\.primaryFailures)) 提示=\(results.map(\.hints)) 設定=\(results.map(\.setting)) 其他主機=\(results.map(\.otherHosts))")
    }

    private func runHintPeer(_ peer: HintPeer) async throws {
        let token = try String(contentsOf: peer.root.appendingPathComponent(".owner"), encoding: .utf8)
        let uuid = try XCTUnwrap(UUID(uuidString: token))
        let defaults = try XCTUnwrap(HintDefaults(suiteName: "com.utuvo.type.isolated.\(uuid.uuidString)"))
        let context = try IsolatedContext.joiningTestRoot(peer.root, defaults: defaults)
        let prefs = AppPreferences(isolation: context)
        XCTAssertTrue(prefs.hasDiskFallbackPromptPending())
        let model = AppModel(preferences: prefs)
        let transport = HostTrackingTransport()
        transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "down"])
        transport.beforeReply = { _ in try peer.rendezvous("ready") }
        defaults.beforeFirstClear = { try peer.rendezvous("writing") }
        model.cloudASRTransport = transport
        model.cleanupTransport = transport
        model.cloudASRKeyLookup = { $0 == .openai || $0 == .gemini ? "fixture" : "" }
        model.prepareDictation(mode: .smart)
        model.setAskForTesting() // 辨識失敗就刪除合成錄音，兩份程序不會爭寫歷史。
        await model.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(), audioURL: try tempAudioFile(in: context), duration: 1)
        XCTAssertTrue(model.statusMessage.contains("http:503"), model.statusMessage)
        let result = HintPeer.Result(
            pid: ProcessInfo.processInfo.processIdentifier,
            hints: model.statusMessage.components(separatedBy: AppPreferences.backupSettingsHint(zh: true)).count - 1,
            primaryFailures: transport.calls.filter { $0.host == "api.openai.com" && $0.path == "/v1/audio/transcriptions" && $0.status == 503 }.count,
            otherHosts: transport.calls.filter { $0.host != "api.openai.com" }.count,
            setting: prefs.latestDiskFallbackSetting())
        try JSONEncoder().encode(result).write(to: peer.file("done"), options: .atomic)
    }
}
