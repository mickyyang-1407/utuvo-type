import XCTest
@testable import UTUVOTypeiOS

/// 送審前要成立的三件事：隱私宣告跟程式一致、App裡找得到隱私權政策、
/// 錄音和文字只送到使用者選的或同意的服務。
final class SubmissionReadinessTests: XCTestCase {
    private static let iosRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    // MARK: - 隱私宣告

    private struct Manifest {
        let reasons: [String: Set<String>]
        let collected: [String: [String: Any]]
        let tracking: Bool?

        init(bundle: URL) throws {
            let data = try Data(contentsOf: bundle.appendingPathComponent("PrivacyInfo.xcprivacy"))
            let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            let apis = plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []
            reasons = Dictionary(uniqueKeysWithValues: apis.map {
                ($0["NSPrivacyAccessedAPIType"] as? String ?? "",
                 Set($0["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? []))
            })
            let types = plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]] ?? []
            collected = Dictionary(uniqueKeysWithValues: types.map { ($0["NSPrivacyCollectedDataType"] as? String ?? "", $0) })
            tracking = plist["NSPrivacyTracking"] as? Bool
        }
    }

    private var keyboardBundle: URL {
        Bundle.main.bundleURL.appendingPathComponent("PlugIns/UTUVOKeyboard.appex")
    }

    /// 讀的是真的包進App的那一份，不是原始檔。
    func testAppPrivacyManifestMatchesWhatTheAppDoes() throws {
        let app = try Manifest(bundle: Bundle.main.bundleURL)
        XCTAssertEqual(app.reasons["NSPrivacyAccessedAPICategoryUserDefaults"], ["CA92.1", "1C8F.1"])
        XCTAssertEqual(app.reasons["NSPrivacyAccessedAPICategoryDiskSpace"], ["E174.1"], "下載模型前會查剩餘空間")
        XCTAssertEqual(app.reasons["NSPrivacyAccessedAPICategorySystemBootTime"], ["35F9.1"], "內附的LiteRT-LM會量時間間隔")
        XCTAssertEqual(app.reasons["NSPrivacyAccessedAPICategoryFileTimestamp"], ["C617.1"], "內附的LiteRT-LM會讀模型檔的資訊")
        try assertCollectedData(app)
    }

    func testKeyboardPrivacyManifestMatchesWhatTheKeyboardDoes() throws {
        let keyboard = try Manifest(bundle: keyboardBundle)
        XCTAssertEqual(keyboard.reasons["NSPrivacyAccessedAPICategoryUserDefaults"], ["CA92.1", "1C8F.1"])
        XCTAssertEqual(keyboard.reasons["NSPrivacyAccessedAPICategorySystemBootTime"], ["35F9.1"], "鍵盤用systemUptime量間隔")
        XCTAssertNil(keyboard.reasons["NSPrivacyAccessedAPICategoryDiskSpace"], "鍵盤沒有查空間，不多報")
        XCTAssertNil(keyboard.reasons["NSPrivacyAccessedAPICategoryFileTimestamp"], "鍵盤沒有讀檔案時間，不多報")
        try assertCollectedData(keyboard)
    }

    private func assertCollectedData(_ manifest: Manifest) throws {
        XCTAssertEqual(manifest.tracking, false)
        XCTAssertEqual(Set(manifest.collected.keys),
                       ["NSPrivacyCollectedDataTypeAudioData", "NSPrivacyCollectedDataTypeOtherUserContent"])
        for (type, entry) in manifest.collected {
            XCTAssertEqual(entry["NSPrivacyCollectedDataTypeTracking"] as? Bool, false, type)
            XCTAssertEqual(entry["NSPrivacyCollectedDataTypePurposes"] as? [String],
                           ["NSPrivacyCollectedDataTypePurposeAppFunctionality"], type)
        }
        // 跟商店上現有的隱私標示一致：錄音不連結身分，文字連結（用使用者自己的服務帳號送出）。
        XCTAssertEqual(manifest.collected["NSPrivacyCollectedDataTypeAudioData"]?["NSPrivacyCollectedDataTypeLinked"] as? Bool, false)
        XCTAssertEqual(manifest.collected["NSPrivacyCollectedDataTypeOtherUserContent"]?["NSPrivacyCollectedDataTypeLinked"] as? Bool, true)
    }

    /// 以後有人在程式裡多用一種要申報的功能、卻沒補宣告，這條會紅。
    func testEverySourceUseOfARequiredReasonAPIIsDeclared() throws {
        let markers: [String: [String]] = [
            "NSPrivacyAccessedAPICategorySystemBootTime": ["systemUptime", "mach_absolute_time"],
            "NSPrivacyAccessedAPICategoryDiskSpace": ["volumeAvailableCapacity", "volumeTotalCapacity", "systemFreeSize", "statfs(", "statvfs("],
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["contentModificationDate", "creationDateKey", ".modificationDate", ".creationDate", "fileModificationDate"],
            "NSPrivacyAccessedAPICategoryActiveKeyboards": ["activeInputModes"],
        ]
        for (folders, bundle) in [(["App", "Shared"], Bundle.main.bundleURL), (["Keyboard", "Shared"], keyboardBundle)] {
            let declared = try Manifest(bundle: bundle).reasons
            for folder in folders {
                let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.iosRoot.appendingPathComponent(folder), includingPropertiesForKeys: nil))
                    .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
                XCTAssertFalse(files.isEmpty)
                for file in files {
                    let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                    for (category, words) in markers where words.contains(where: code.contains) {
                        XCTAssertNotNil(declared[category], "\(folder)/\(file.lastPathComponent) 用到\(category)，\(bundle.lastPathComponent)沒有申報")
                    }
                }
            }
        }
    }

    // MARK: - 錄音和文字送到哪裡

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []
        func add(_ request: URLRequest) { lock.withLock { requests.append(request) } }
        var all: [URLRequest] { lock.withLock { requests } }
        var hosts: [String] { all.compactMap { $0.url?.host } }
    }

    private static let google = "generativelanguage.googleapis.com"
    private static let openai = "api.openai.com"
    private static let fakeKeys: [SmartCleanup.Provider: String] = [
        .gemini: "fixture-gemini", .openai: "fixture-openai", .groq: "fixture-groq",
    ]
    private static let owner: [String: String] = [google: "fixture-gemini", openai: "fixture-openai", "api.groq.com": "fixture-groq"]

    /// 主要服務（Google）照`primaryStatus`回，其他服務一律成功。
    private static func transport(_ sent: Sent, primaryStatus: Int) -> SmartCleanup.Transport {
        { request in
            sent.add(request)
            let status = request.url?.host == google ? primaryStatus : 200
            let body = #"{"text":"請確認這段文字","choices":[{"message":{"content":"請確認這段文字"}}],"candidates":[{"content":{"parts":[{"text":"請確認這段文字"}]}}]}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private struct Case {
        var name: String
        var hasPrimaryKey = true
        var primaryStatus = 200
        var fallback = "off"
        var consent = true
        var mode = DictationProcessingMode.cloud
        var audio: Set<String>
        var text: Set<String>
        var assistant: Set<String>
    }

    /// 三把假金鑰都存著：Google是使用者選的，OpenAI是指定的備援，Groq只是以前存過、沒有同意當備援。
    func testAudioAndTextOnlyReachTheChosenOrAgreedService() async throws {
        let prefs = SmartCleanup.settingsDefaults
        let names = [DictationRouteSettings.modeKey, DictationRouteSettings.asrProviderKey, DictationRouteSettings.audioConsentKey,
                     SmartCleanup.providerKey, SmartCleanup.fallbackProviderKey, SmartCleanup.enabledKey]
        let saved = names.map { prefs.object(forKey: $0) }
        guard SmartCleanup.Provider.allCases.allSatisfy({ SmartCleanup.key(for: $0).isEmpty }) else {
            throw XCTSkip("要在沒有存過金鑰的模擬器上跑")
        }
        defer {
            for (name, value) in zip(names, saved) { prefs.set(value, forKey: name) }
            Self.fakeKeys.keys.forEach { SmartCleanup.deleteKey(for: $0) }
        }

        let g = Self.google, o = Self.openai
        let cases = [
            Case(name: "正常", fallback: "openai", audio: [g], text: [g], assistant: [g]),
            Case(name: "缺主金鑰，備援關閉", hasPrimaryKey: false, audio: [], text: [], assistant: []),
            Case(name: "缺主金鑰，備援選OpenAI", hasPrimaryKey: false, fallback: "openai", audio: [o], text: [o], assistant: []),
            Case(name: "限流，備援關閉", primaryStatus: 429, audio: [g], text: [g], assistant: [g]),
            Case(name: "限流，備援選OpenAI", primaryStatus: 429, fallback: "openai", audio: [g, o], text: [g, o], assistant: [g]),
            Case(name: "服務故障，備援關閉", primaryStatus: 503, audio: [g], text: [g], assistant: [g]),
            Case(name: "沒同意上傳錄音，備援選OpenAI", primaryStatus: 429, fallback: "openai", consent: false, audio: [], text: [g, o], assistant: [g]),
            Case(name: "缺主金鑰又沒同意上傳錄音", hasPrimaryKey: false, fallback: "openai", consent: false, audio: [], text: [o], assistant: []),
            Case(name: "本機模式", fallback: "openai", mode: .local, audio: [], text: [], assistant: []),
        ]

        for item in cases {
            for (provider, key) in Self.fakeKeys { XCTAssertTrue(SmartCleanup.saveKey(key, for: provider)) }
            if !item.hasPrimaryKey { SmartCleanup.deleteKey(for: .gemini) }
            DictationRouteSettings.mode = item.mode
            DictationRouteSettings.asrProvider = .gemini
            DictationRouteSettings.audioUploadAuthorized = item.consent
            SmartCleanup.provider = .gemini
            prefs.set(true, forKey: SmartCleanup.enabledKey)
            SmartCleanup.fallbackProviderSetting = item.fallback

            let audio = Sent()
            if let route = CloudASR.route() {
                _ = await CloudASR.transcribe((0..<16_000).map { Float(sin(Double($0) * 0.05)) * 0.3 },
                                              language: "zh-TW", hotwords: [], provider: route.provider, key: route.key,
                                              fallbackProviders: CloudASR.configuredBackups(excluding: route.provider),
                                              transport: Self.transport(audio, primaryStatus: item.primaryStatus),
                                              log: { _, _, _, _, _, _ in })
            }
            XCTAssertEqual(Set(audio.hosts), item.audio, "\(item.name)：錄音")

            let text = Sent()
            _ = await SmartCleanup.finalize("請確認這段文字", language: "zh-TW", terms: { _ in [] },
                                            transport: Self.transport(text, primaryStatus: item.primaryStatus),
                                            onDevice: nil, log: { _, _, _, _ in })
            XCTAssertEqual(Set(text.hosts), item.text, "\(item.name)：整理文字")

            let assistant = Sent()
            if let route = SmartCleanup.completionRoute() {
                _ = try? await SmartCleanup.complete(system: "翻譯", user: "請確認這段文字", provider: route.provider, key: route.key,
                                                     transport: Self.transport(assistant, primaryStatus: item.primaryStatus))
            }
            XCTAssertEqual(Set(assistant.hosts), item.assistant, "\(item.name)：改寫與翻譯")

            // 每家只收得到自己的金鑰。
            for request in audio.all + text.all + assistant.all {
                let seen = (request.allHTTPHeaderFields ?? [:]).values.joined() + (request.url?.absoluteString ?? "")
                    + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                let mine = Self.owner[request.url?.host ?? ""]
                for key in Self.fakeKeys.values where key != mine {
                    XCTAssertFalse(seen.contains(key), "\(item.name)：\(request.url?.host ?? "")收到別家的金鑰")
                }
            }
        }
    }
}
