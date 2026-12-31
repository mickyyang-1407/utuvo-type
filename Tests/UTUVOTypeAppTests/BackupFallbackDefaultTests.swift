import XCTest
import UTUVOTypeCore
@testable import UTUVOTypeApp

@MainActor
final class FallbackCapturedTarget: DictationDestination {
    var supportsCorrection = true
    var valid = true
    var text = ""
    var replacements = 0
    func insert(_ text: String) async -> Bool {
        guard valid else { return false }
        self.text = text
        return true
    }
    func replaceInsertedText(with text: String) -> Bool {
        guard valid else { return false }
        self.text = text
        replacements += 1
        return true
    }
    func invalidate() { valid = false }
    func textPresent(_ text: String) -> Bool { false }
}

@MainActor
final class HostTrackingTransport: CleanupTransport {
    struct Call {
        let host: String
        let path: String
        let model: String?
        let systemMessage: String?
        let userMessage: String?
        var status: Int?
    }
    private var queues: [String: [(Int, Data)]] = [:]
    private(set) var calls: [Call] = []
    var beforeReply: ((Call) async throws -> Void)?
    var afterReply: ((Call) -> Void)?

    func enqueue(host: String, status: Int = 200, bodyJSON: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: bodyJSON)) ?? Data()
        queues[host, default: []].append((status, data))
    }

    func count(host: String) -> Int {
        calls.filter { $0.host == host }.count
    }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let url = request.url, let host = url.host else {
            throw URLError(.badURL)
        }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let messages = body?["messages"] as? [[String: String]]
        let index = calls.count
        let contents = body?["contents"] as? [[String: Any]]
        let parts = contents?.first?["parts"] as? [[String: Any]]
        calls.append(Call(host: host, path: url.path, model: body?["model"] as? String, systemMessage: messages?.first?["content"],
                          userMessage: messages?.last?["content"] ?? parts?.first?["text"] as? String))
        guard queues[host]?.isEmpty == false else {
            throw URLError(.cannotConnectToHost)
        }
        let (status, data) = queues[host]!.removeFirst()
        try await beforeReply?(calls[index])
        calls[index].status = status
        afterReply?(calls[index])
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (data, response)
    }
}

@MainActor
final class BackupFallbackDefaultTests: XCTestCase {
    func pcm16Sample(seconds: Double = 1.0) -> Data {
        var data = Data()
        let count = Int(seconds * 16_000)
        for i in 0..<count {
            var sample = Int16(sin(Double(i) * 2 * .pi * 440 / 16_000) * 8_000).littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        return data
    }

    func tempAudioFile(in context: IsolatedContext) throws -> URL {
        let url = context.applicationSupportDirectory.appendingPathComponent("tmp-\(UUID().uuidString).caf")
        try Data("synthetic-audio".utf8).write(to: url)
        return url
    }

    func testNewInstallDefaultsFallbackOffAndSendsOnlyToSelectedProviderOnFailure() async throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }

        let prefs = AppPreferences(isolation: context)
        XCTAssertEqual(prefs.cleanupFallbackProvider, "off")
        XCTAssertFalse(prefs.cleanupFallbackPromptPending)

        let reopened = AppPreferences(isolation: context)
        XCTAssertEqual(reopened.cleanupFallbackProvider, "off")
        XCTAssertFalse(reopened.cleanupFallbackPromptPending)

        // When fallback is off, primary Cloud ASR failure sends 0 requests to 2nd host even with multiple saved keys.
        let asrKeys: [MacCloudASR.Provider: String] = [.openai: "fake-openai-key", .gemini: "fake-gemini-key"]
        let fallbackIDs = CloudFailoverPolicy.orderedASRCandidates(
            primary: MacCloudASR.Provider.openai.rawValue,
            fallbackSetting: prefs.cleanupFallbackProvider,
            hasKey: { id in
                guard let provider = MacCloudASR.Provider(rawValue: id) else { return false }
                return !(asrKeys[provider] ?? "").isEmpty
            }
        ).dropFirst()
        let asrBackups = fallbackIDs.compactMap { id -> (MacCloudASR.Provider, String)? in
            guard let provider = MacCloudASR.Provider(rawValue: id), let key = asrKeys[provider] else { return nil }
            return (provider, key)
        }

        let asrTransport = HostTrackingTransport()
        asrTransport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "overloaded"])
        asrTransport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "overloaded"])
        asrTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
            "candidates": [["content": ["parts": [["text": "備援辨識"]]]]]
        ])

        let asrOutcome = await MacCloudASR.transcribe(
            pcm16: pcm16Sample(),
            language: "zh-TW",
            hotwords: [],
            outputScript: .traditional,
            key: "fake-openai-key",
            provider: .openai,
            transport: asrTransport,
            fallbackProviders: asrBackups
        )
        XCTAssertEqual(asrOutcome, .failed("http:503"))
        XCTAssertEqual(asrTransport.count(host: "generativelanguage.googleapis.com"), 0)

        // New install should NOT show upgrade settings hint on failure in AppModel either.
        let model = AppModel(preferences: reopened)
        let target = FallbackCapturedTarget()
        model.captureDestination = { _ in target }
        reopened.cloudASREnabled = true
        reopened.cloudASRProvider = .openai
        model.cloudASRTransport = asrTransport
        model.cloudASRKeyLookup = { asrKeys[$0] ?? "" }
        model.prepareDictation(mode: .smart)
        await model.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(),
            audioURL: try tempAudioFile(in: context),
            duration: 1.0,
            localFallbackTranscript: "本機保留文字"
        )
        XCTAssertEqual(asrTransport.count(host: "generativelanguage.googleapis.com"), 0)
        XCTAssertFalse(model.statusMessage.contains("要不要在失敗時改用另一家"))
        XCTAssertEqual(model.lastOutput, "本機保留文字")
        XCTAssertEqual(model.isolatedPastePayload, "本機保留文字")
        XCTAssertEqual(reopened.historyRecords.first?.output, "本機保留文字")

        // When fallback is off, primary Smart Cleanup failure sends 0 requests to 2nd host even with multiple saved keys.
        let cleanupTransport = HostTrackingTransport()
        cleanupTransport.enqueue(host: "api.openai.com", status: 429, bodyJSON: ["error": "rate_limit"])
        cleanupTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
            "choices": [["message": ["content": "備援整理。"]]]
        ])

        let cleaned = await SmartCleanup.clean(
            "嗯我們明天下午三點開會",
            config: CleanupConfig(
                enabled: true,
                provider: .openai,
                customEndpoint: "",
                customModel: "",
                language: "zh-TW",
                personal: [:],
                enabledPacks: [],
                style: .concise,
                fallbackProvider: prefs.cleanupFallbackProvider
            ),
            transport: cleanupTransport,
            credentialLookup: { provider in
                switch provider {
                case .openai: return "fake-openai-key"
                case .gemini: return "fake-gemini-key"
                default: return ""
                }
            }
        )
        XCTAssertNil(cleaned)
        XCTAssertEqual(cleanupTransport.count(host: "generativelanguage.googleapis.com"), 0)
    }

    func testUpgradedUserNeverTouchedSwitchesToOffShowsOneTimeHintAndSettingsChangeEnablesBackup() async throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }

        // Simulate 0.1.21 install where user never touched cleanupFallbackProvider (key is absent).
        context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
        context.userDefaults.set(SmartCleanupProvider.openai.rawValue, forKey: AppPreferences.Keys.cleanupProvider)
        context.userDefaults.set(AppLanguageChoice.traditionalChinese.rawValue, forKey: AppPreferences.Keys.appLanguage)
        XCTAssertNil(context.userDefaults.object(forKey: AppPreferences.Keys.cleanupFallbackProvider))

        let prefs = AppPreferences(isolation: context)
        XCTAssertEqual(prefs.cleanupFallbackProvider, "off")
        XCTAssertTrue(prefs.cleanupFallbackPromptPending)

        // Reopening before any cloud failure keeps pending flag intact.
        let reopenedBeforeFailure = AppPreferences(isolation: context)
        XCTAssertEqual(reopenedBeforeFailure.cleanupFallbackProvider, "off")
        XCTAssertTrue(reopenedBeforeFailure.cleanupFallbackPromptPending)

        reopenedBeforeFailure.cloudASREnabled = true
        reopenedBeforeFailure.cloudASRProvider = .openai
        reopenedBeforeFailure.cleanupEnabled = false

        let transport = HostTrackingTransport()
        transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "overloaded"])
        transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "overloaded"])
        transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
            "candidates": [["content": ["parts": [["text": "備援辨識成功"]]]]]
        ])

        let model = AppModel(preferences: reopenedBeforeFailure)
        let target = FallbackCapturedTarget()
        model.captureDestination = { _ in target }
        model.cloudASRTransport = transport
        model.cloudASRKeyLookup = { provider in
            switch provider {
            case .openai: return "fake-openai-key"
            case .gemini: return "fake-gemini-key"
            default: return ""
            }
        }

        // First cloud failure sends 0 to 2nd host, keeps fallback off, appends inline hint once.
        model.prepareDictation(mode: .smart)
        await model.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(),
            audioURL: try tempAudioFile(in: context),
            duration: 1.5,
            localFallbackTranscript: "我剛才說的話不能不見"
        )
        XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
        XCTAssertEqual(model.lastOutput, "我剛才說的話不能不見")
        XCTAssertEqual(model.isolatedPastePayload, "我剛才說的話不能不見")
        XCTAssertEqual(model.preferences.historyRecords.first?.output, "我剛才說的話不能不見")
        XCTAssertFalse(model.preferences.cleanupFallbackPromptPending)
        XCTAssertEqual(reopenedBeforeFailure.cleanupFallbackProvider, "off")
        XCTAssertTrue(
            model.statusMessage.contains("要不要在失敗時改用另一家，可以到設定的雲端分頁打開"),
            model.statusMessage
        )

        // Second cloud failure without changing Settings keeps it off and does NOT show hint again.
        model.prepareDictation(mode: .smart)
        await model.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(),
            audioURL: try tempAudioFile(in: context),
            duration: 1.5,
            localFallbackTranscript: "第二次也不會變"
        )
        XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
        XCTAssertFalse(model.statusMessage.contains("要不要在失敗時改用另一家"))
        XCTAssertEqual(reopenedBeforeFailure.cleanupFallbackProvider, "off")

        // Only Settings changes cleanupFallbackProvider; selecting Gemini enables failover for next recording.
        reopenedBeforeFailure.cleanupFallbackProvider = "gemini"
        XCTAssertEqual(AppPreferences(isolation: context).cleanupFallbackProvider, "gemini")

        model.prepareDictation(mode: .smart)
        await model.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(),
            audioURL: try tempAudioFile(in: context),
            duration: 1.5,
            localFallbackTranscript: "本機備案"
        )
        XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 1)
        XCTAssertEqual(model.lastOutput, "備援辨識成功")
        XCTAssertEqual(model.isolatedPastePayload, "備援辨識成功")
    }

    func testUpgradedHintAppearsOnceAcrossCleanupFailurePathsAndNeverAutoEnables() async throws {
        // 1. Background AX insertion (deliverImmediate) failure appends hint once, keeps setting off.
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
            context.userDefaults.set(AppLanguageChoice.traditionalChinese.rawValue, forKey: AppPreferences.Keys.appLanguage)

            let prefs = AppPreferences(isolation: context)
            prefs.mode = .smart
            prefs.cleanupProvider = .openai

            let transport = HostTrackingTransport()
            transport.enqueue(host: "api.openai.com", status: 429, bodyJSON: ["error": "rate_limit"])
            transport.enqueue(host: "api.openai.com", status: 429, bodyJSON: ["error": "rate_limit"])
            transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
                "choices": [["message": ["content": "備援整理成功"]]]
            ])

            let model = AppModel(preferences: prefs)
            let target = FallbackCapturedTarget()
            model.captureDestination = { _ in target }
            model.cleanupTransport = transport
            model.cleanupKeyLookup = { provider in
                switch provider {
                case .openai: return "fake-openai-key"
                case .gemini: return "fake-gemini-key"
                default: return ""
                }
            }

            model.prepareDictation(mode: .smart)
            await model.completeSyntheticDictation("這段話一定要保留下來")
            await model.waitForBackgroundCleanup()
            XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
            XCTAssertEqual(target.text, "這段話一定要保留下來")
            XCTAssertTrue(model.statusMessage.contains("要不要在失敗時改用另一家，可以到設定的雲端分頁打開"), model.statusMessage)
            XCTAssertEqual(prefs.cleanupFallbackProvider, "off")
            XCTAssertFalse(AppPreferences(isolation: context).cleanupFallbackPromptPending)

            // Second failure sends 0 to 2nd host and does NOT repeat hint.
            let secondTarget = FallbackCapturedTarget()
            model.captureDestination = { _ in secondTarget }
            model.prepareDictation(mode: .smart)
            await model.completeSyntheticDictation("第二句話也要保留")
            await model.waitForBackgroundCleanup()
            XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
            XCTAssertEqual(secondTarget.text, "第二句話也要保留")
            XCTAssertFalse(model.statusMessage.contains("要不要在失敗時改用另一家"), model.statusMessage)
        }

        // 2. Clipboard fallback (pasteWithoutCapture) failure appends hint once to status & history note, keeps off.
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
            context.userDefaults.set(AppLanguageChoice.traditionalChinese.rawValue, forKey: AppPreferences.Keys.appLanguage)

            let prefs = AppPreferences(isolation: context)
            prefs.mode = .smart
            prefs.cleanupProvider = .openai

            let transport = HostTrackingTransport()
            transport.enqueue(host: "api.openai.com", status: 500, bodyJSON: ["error": "server"])
            transport.enqueue(host: "api.anthropic.com", status: 200, bodyJSON: [
                "choices": [["message": ["content": "Claude備援"]]]
            ])

            let model = AppModel(preferences: prefs)
            model.captureDestination = { _ in nil }
            model.cleanupTransport = transport
            model.cleanupKeyLookup = { provider in
                switch provider {
                case .openai: return "fake-openai-key"
                case .claude: return "fake-claude-key"
                default: return ""
                }
            }

            model.prepareDictation(mode: .smart)
            await model.completeSyntheticDictation("關掉也沒問題的這句")
            XCTAssertEqual(transport.count(host: "api.anthropic.com"), 0)
            XCTAssertEqual(model.lastOutput, "關掉也沒問題的這句")
            XCTAssertTrue(model.statusMessage.contains("要不要在失敗時改用另一家，可以到設定的雲端分頁打開"), model.statusMessage)
            XCTAssertTrue((prefs.historyRecords.first?.note ?? "").contains("要不要在失敗時改用另一家"))
            XCTAssertEqual(prefs.cleanupFallbackProvider, "off")
            XCTAssertFalse(prefs.cleanupFallbackPromptPending)
        }
    }

    func testFidelityRejectionAndSingleKeyDoNotTriggerBackupPrompt() async throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }
        context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)

        let prefs = AppPreferences(isolation: context)
        prefs.mode = .smart
        prefs.cleanupProvider = .openai

        // Fidelity rejection (status 200 but numbers altered -> rejected) must not consume hint.
        let rejectTransport = HostTrackingTransport()
        rejectTransport.enqueue(host: "api.openai.com", status: 200, bodyJSON: [
            "choices": [["message": ["content": "會議金額 999 元"]]]
        ])

        let model = AppModel(preferences: prefs)
        let target = FallbackCapturedTarget()
        model.captureDestination = { _ in target }
        model.cleanupTransport = rejectTransport
        model.cleanupKeyLookup = { provider in
            switch provider {
            case .openai: return "fake-openai-key"
            case .gemini: return "fake-gemini-key"
            default: return ""
            }
        }

        model.prepareDictation(mode: .smart)
        await model.completeSyntheticDictation("會議金額 123 元")
        await model.waitForBackgroundCleanup()
        XCTAssertFalse(model.statusMessage.contains("要不要在失敗時改用另一家"))
        XCTAssertTrue(prefs.cleanupFallbackPromptPending)

        // Single key only (no second saved key): cloud failure must not show hint.
        let failTransport = HostTrackingTransport()
        failTransport.enqueue(host: "api.openai.com", status: 429, bodyJSON: ["error": "rate_limit"])
        model.cleanupTransport = failTransport
        model.cleanupKeyLookup = { $0 == .openai ? "fake-openai-key" : "" }

        model.prepareDictation(mode: .smart)
        await model.completeSyntheticDictation("只有一把金鑰的失敗")
        await model.waitForBackgroundCleanup()
        XCTAssertFalse(model.statusMessage.contains("要不要在失敗時改用另一家"))
        XCTAssertTrue(prefs.cleanupFallbackPromptPending)
    }

    func testUpgradedUserExplicitChoiceIsPreserved() async throws {
        for choice in ["auto", "off", "gemini", "claude"] {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }

            context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
            context.userDefaults.set(choice, forKey: AppPreferences.Keys.cleanupFallbackProvider)

            let prefs = AppPreferences(isolation: context)
            XCTAssertEqual(prefs.cleanupFallbackProvider, choice)
            XCTAssertFalse(prefs.cleanupFallbackPromptPending)

            let reopened = AppPreferences(isolation: context)
            XCTAssertEqual(reopened.cleanupFallbackProvider, choice)
            XCTAssertFalse(reopened.cleanupFallbackPromptPending)
        }

        // Explicit "auto" keeps failover working on primary failure and never shows upgrade hint.
        let context = try IsolatedContext.make()
        defer { context.tearDown() }
        context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
        context.userDefaults.set("auto", forKey: AppPreferences.Keys.cleanupFallbackProvider)

        let prefs = AppPreferences(isolation: context)
        prefs.cloudASREnabled = true
        prefs.cloudASRProvider = .openai
        prefs.cleanupEnabled = false

        let transport = HostTrackingTransport()
        transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "overloaded"])
        transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
            "candidates": [["content": ["parts": [["text": "保留自動備援成功"]]]]]
        ])

        let model = AppModel(preferences: prefs)
        let target = FallbackCapturedTarget()
        model.captureDestination = { _ in target }
        model.cloudASRTransport = transport
        model.cloudASRKeyLookup = { provider in
            switch provider {
            case .openai: return "fake-openai-key"
            case .gemini: return "fake-gemini-key"
            default: return ""
            }
        }

        model.prepareDictation(mode: .smart)
        await model.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(),
            audioURL: try tempAudioFile(in: context),
            duration: 1.0,
            localFallbackTranscript: "本機結果"
        )
        XCTAssertEqual(transport.count(host: "api.openai.com"), 1)
        XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 1)
        XCTAssertEqual(model.lastOutput, "保留自動備援成功")
        XCTAssertEqual(model.isolatedPastePayload, "保留自動備援成功")
        XCTAssertFalse(model.statusMessage.contains("要不要在失敗時改用另一家"))

        // Ambiguous/corrupted legacy value on upgraded install falls back to off and marks pending hint.
        let ambiguousContext = try IsolatedContext.make()
        defer { ambiguousContext.tearDown() }
        ambiguousContext.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
        ambiguousContext.userDefaults.set("unknown-legacy-value", forKey: AppPreferences.Keys.cleanupFallbackProvider)
        let ambiguousPrefs = AppPreferences(isolation: ambiguousContext)
        XCTAssertEqual(ambiguousPrefs.cleanupFallbackProvider, "off")
        XCTAssertTrue(ambiguousPrefs.cleanupFallbackPromptPending)
    }

    func testSettingsBackupDestinationDescriptionsZhAndEn() throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }

        let prefs = AppPreferences(isolation: context)
        prefs.cloudASRProvider = .openai
        prefs.cleanupProvider = .openai

        // Default off (Traditional Chinese)
        prefs.appLanguage = .traditionalChinese
        let zhOff = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai || $0 == .gemini },
            hasCleanupKey: { $0 == .openai || $0 == .claude }
        )
        XCTAssertTrue(zhOff.contains("備援目前已關閉"), zhOff)
        XCTAssertTrue(zhOff.contains("只會送到你選的那一家"), zhOff)
        XCTAssertTrue(zhOff.contains("錄音"), zhOff)
        XCTAssertTrue(zhOff.contains("逐字稿"), zhOff)
        XCTAssertTrue(zhOff.contains("周邊脈絡"), zhOff)
        XCTAssertTrue(prefs.cloudASRBackupSummary(hasASRKey: { $0 == .openai || $0 == .gemini }).contains("備援目前已關閉"))

        // Auto enabled (Traditional Chinese): names Gemini for ASR audio and Claude for cleanup transcript.
        prefs.cleanupFallbackProvider = "auto"
        let zhAuto = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai || $0 == .gemini },
            hasCleanupKey: { $0 == .openai || $0 == .claude }
        )
        XCTAssertTrue(zhAuto.contains("錄音會改送到Gemini"), zhAuto)
        XCTAssertTrue(zhAuto.contains("逐字稿與周邊脈絡會改送到Claude"), zhAuto)
        XCTAssertTrue(prefs.cloudASRBackupSummary(hasASRKey: { $0 == .openai || $0 == .gemini }).contains("錄音會改送到Gemini"))

        // English
        prefs.appLanguage = .english
        let enAuto = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai || $0 == .gemini },
            hasCleanupKey: { $0 == .openai || $0 == .claude }
        )
        XCTAssertTrue(enAuto.contains("send audio to Gemini"), enAuto)
        XCTAssertTrue(enAuto.contains("send transcripts and surrounding context to Claude"), enAuto)
        XCTAssertTrue(prefs.cloudASRBackupSummary(hasASRKey: { $0 == .openai || $0 == .gemini }).contains("audio is sent to Gemini"))

        prefs.cleanupFallbackProvider = "off"
        let enOff = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai || $0 == .gemini },
            hasCleanupKey: { $0 == .openai || $0 == .claude }
        )
        XCTAssertTrue(enOff.contains("Backup is off"), enOff)
        XCTAssertTrue(enOff.contains("only to the provider you chose"), enOff)
        XCTAssertTrue(enOff.contains("audio"), enOff)
        XCTAssertTrue(enOff.contains("transcripts"), enOff)
        XCTAssertTrue(enOff.contains("surrounding context"), enOff)
    }

    // MARK: - 第二輪退修回歸測試（948bc57 紅 → 退修後綠）

    /// 審查第1題＋第2項：備援關閉時，即使同一家因 400 拿掉參數重試，第二家主機收到次數必須為 0；且說明不准寫「只送一次請求」。
    func testOffBackupAllowsSameProviderRetryAndZeroRequestsToSecondHost() async throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }

        let prefs = AppPreferences(isolation: context)
        prefs.cleanupFallbackProvider = "off"
        prefs.cloudASRProvider = .gemini
        prefs.cleanupProvider = .gemini

        // 1. Cloud ASR: Gemini 400 (retry same host without thinkingConfig) -> 200; OpenAI host receives 0.
        let asrTransport = HostTrackingTransport()
        asrTransport.enqueue(host: "generativelanguage.googleapis.com", status: 400, bodyJSON: ["error": "bad thinkingConfig"])
        asrTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
            "candidates": [["content": ["parts": [["text": "同家重試成功"]]]]]
        ])
        asrTransport.enqueue(host: "api.openai.com", status: 200, bodyJSON: ["text": "不該送到這裡"])

        let asrOutcome = await MacCloudASR.transcribe(
            pcm16: pcm16Sample(),
            language: "zh-TW",
            hotwords: [],
            outputScript: .traditional,
            key: "fake-gemini-key",
            provider: .gemini,
            transport: asrTransport,
            fallbackProviders: []
        )
        XCTAssertEqual(asrOutcome, .ok("同家重試成功"))
        XCTAssertEqual(asrTransport.count(host: "generativelanguage.googleapis.com"), 2)
        XCTAssertEqual(asrTransport.count(host: "api.openai.com"), 0)

        // 2. Smart Cleanup: Gemini 400 -> 503; OpenAI host receives 0.
        let cleanupTransport = HostTrackingTransport()
        cleanupTransport.enqueue(host: "generativelanguage.googleapis.com", status: 400, bodyJSON: ["error": "bad param"])
        cleanupTransport.enqueue(host: "generativelanguage.googleapis.com", status: 503, bodyJSON: ["error": "unavailable"])
        cleanupTransport.enqueue(host: "api.openai.com", status: 200, bodyJSON: [
            "choices": [["message": ["content": "不該送到第二家"]]]
        ])

        let cleaned = await SmartCleanup.clean(
            "嗯明天三點開會",
            config: CleanupConfig(
                enabled: true,
                provider: .gemini,
                customEndpoint: "",
                customModel: "",
                language: "zh-TW",
                personal: [:],
                enabledPacks: [],
                style: .concise,
                fallbackProvider: prefs.cleanupFallbackProvider
            ),
            transport: cleanupTransport,
            credentialLookup: { $0 == .gemini ? "fake-gemini-key" : ($0 == .openai ? "fake-openai-key" : "") }
        )
        XCTAssertNil(cleaned)
        XCTAssertEqual(cleanupTransport.count(host: "generativelanguage.googleapis.com"), 2)
        XCTAssertEqual(cleanupTransport.count(host: "api.openai.com"), 0)

        // 3. Descriptions must not say "只送一次請求" / "只會試一次" / "only one request".
        prefs.appLanguage = .traditionalChinese
        let zhSummary = prefs.backupDestinationSummary(hasASRKey: { $0 == .gemini || $0 == .openai },
                                                       hasCleanupKey: { $0 == .gemini || $0 == .openai })
        let zhAsrSummary = prefs.cloudASRBackupSummary(hasASRKey: { $0 == .gemini || $0 == .openai })
        XCTAssertFalse(zhSummary.contains("只會送出一次請求"), zhSummary)
        XCTAssertFalse(zhSummary.contains("只送一次請求"), zhSummary)
        XCTAssertFalse(zhAsrSummary.contains("只會試一次"), zhAsrSummary)
        XCTAssertTrue(zhSummary.contains("只會送到你選的那一家"), zhSummary)
        XCTAssertTrue(zhAsrSummary.contains("只會送到你選的這一家"), zhAsrSummary)

        prefs.appLanguage = .english
        let enSummary = prefs.backupDestinationSummary(hasASRKey: { $0 == .gemini || $0 == .openai },
                                                       hasCleanupKey: { $0 == .gemini || $0 == .openai })
        let enAsrSummary = prefs.cloudASRBackupSummary(hasASRKey: { $0 == .gemini || $0 == .openai })
        XCTAssertFalse(enSummary.contains("only one request"), enSummary)
        XCTAssertFalse(enAsrSummary.contains("try Gemini once"), enAsrSummary)
        XCTAssertTrue(enSummary.contains("only to the provider you chose"), enSummary)
    }

    /// 審查第1題＋工單第2條：打開前的說明就必須講清楚錄音與逐字稿都會送、送到哪一家，並寫出智慧整理的周邊脈絡。
    func testSettingsPreEnableSummaryExplainsAudioTranscriptContextAndDestinations() throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }

        let prefs = AppPreferences(isolation: context)
        prefs.cloudASRProvider = .openai
        prefs.cleanupProvider = .openai
        prefs.cleanupFallbackProvider = "off"
        prefs.appLanguage = .traditionalChinese

        let zhOff = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai || $0 == .gemini },
            hasCleanupKey: { $0 == .openai || $0 == .claude }
        )
        XCTAssertTrue(zhOff.contains("錄音"), zhOff)
        XCTAssertTrue(zhOff.contains("逐字稿"), zhOff)
        XCTAssertTrue(zhOff.contains("Gemini"), zhOff)
        XCTAssertTrue(zhOff.contains("Claude"), zhOff)
        XCTAssertTrue(zhOff.contains("周邊脈絡") || zhOff.contains("游標前後"), zhOff)

        prefs.appLanguage = .english
        let enOff = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai || $0 == .gemini },
            hasCleanupKey: { $0 == .openai || $0 == .claude }
        )
        XCTAssertTrue(enOff.contains("audio"), enOff)
        XCTAssertTrue(enOff.contains("transcripts"), enOff)
        XCTAssertTrue(enOff.contains("Gemini"), enOff)
        XCTAssertTrue(enOff.contains("Claude"), enOff)
        XCTAssertTrue(enOff.contains("surrounding context") || enOff.contains("window title"), enOff)
    }

    /// 審查第8項＋工單第2條：自訂百鍊 Formatter endpoint 時，顯示實際主機名稱，不寫百鍊／Bailian。
    func testCustomBailianEndpointShowsHostnameInsteadOfBailian() throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }

        let prefs = AppPreferences(isolation: context)
        prefs.bailianFormatterEndpoint = "https://custom-llm.example.com/v1/chat/completions"
        prefs.cleanupProvider = .openai
        prefs.cleanupFallbackProvider = "dashscope"

        prefs.appLanguage = .traditionalChinese
        let zh = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai },
            hasCleanupKey: { $0 == .openai || $0 == .dashscope }
        )
        XCTAssertTrue(zh.contains("custom-llm.example.com"), zh)
        XCTAssertFalse(zh.contains("百鍊"), zh)
        XCTAssertFalse(zh.contains("Bailian"), zh)

        prefs.appLanguage = .english
        let en = prefs.backupDestinationSummary(
            hasASRKey: { $0 == .openai },
            hasCleanupKey: { $0 == .openai || $0 == .dashscope }
        )
        XCTAssertTrue(en.contains("custom-llm.example.com"), en)
        XCTAssertFalse(en.contains("百鍊"), en)
        XCTAssertFalse(en.contains("Bailian"), en)
    }

    /// 審查第5項＋工單第1條：雙開 App 時，第一份失敗後在原失敗訊息後面顯示一次設定提示，第二份不重問且設定維持關閉。
    func testDualInstanceShowsInlineHintOnceWithoutChangingSetting() async throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }

        context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
        context.userDefaults.set(AppLanguageChoice.traditionalChinese.rawValue, forKey: AppPreferences.Keys.appLanguage)

        let prefsA = AppPreferences(isolation: context)
        prefsA.cloudASREnabled = true
        prefsA.cloudASRProvider = .openai
        prefsA.cleanupEnabled = false

        let prefsB = AppPreferences(isolation: context)
        prefsB.cloudASREnabled = true
        prefsB.cloudASRProvider = .openai
        prefsB.cleanupEnabled = false

        let transport = HostTrackingTransport()
        transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "overloaded"])
        transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "overloaded"])
        transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
            "candidates": [["content": ["parts": [["text": "不該送到"]]]]]
        ])

        let modelA = AppModel(preferences: prefsA)
        modelA.captureDestination = { _ in FallbackCapturedTarget() }
        modelA.cloudASRTransport = transport
        modelA.cloudASRKeyLookup = { $0 == .openai ? "k1" : ($0 == .gemini ? "k2" : "") }

        let modelB = AppModel(preferences: prefsB)
        modelB.captureDestination = { _ in FallbackCapturedTarget() }
        modelB.cloudASRTransport = transport
        modelB.cloudASRKeyLookup = { $0 == .openai ? "k1" : ($0 == .gemini ? "k2" : "") }

        modelA.prepareDictation(mode: .smart)
        await modelA.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(),
            audioURL: try tempAudioFile(in: context),
            duration: 1.0,
            localFallbackTranscript: "保留的文字"
        )
        XCTAssertTrue(
            modelA.statusMessage.contains("要不要在失敗時改用另一家，可以到設定的雲端分頁打開"),
            modelA.statusMessage
        )
        XCTAssertEqual(prefsA.cleanupFallbackProvider, "off")
        XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)

        // Second instance still has old in-memory pending flag if not re-reading disk; must NOT show hint again.
        modelB.prepareDictation(mode: .smart)
        await modelB.completeSyntheticCloudASRDictation(
            pcm16: pcm16Sample(),
            audioURL: try tempAudioFile(in: context),
            duration: 1.0,
            localFallbackTranscript: "第二段文字"
        )
        XCTAssertFalse(
            modelB.statusMessage.contains("要不要在失敗時改用另一家，可以到設定的雲端分頁打開"),
            modelB.statusMessage
        )
        XCTAssertEqual(prefsB.cleanupFallbackProvider, "off")
        XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
    }

    /// 審查第5、6項＋工單第3條：
    /// 1) 另一份 App 把備援關掉時，記憶體拿著舊值的 App 在送到第二家前重讀硬碟後不送第二家；
    /// 2) 開始錄音時備援是關的，中途打開備援，這一段仍然不送第二家。
    func testDiskReReadBeforeFailoverAndFreezePerRecording() async throws {
        // 1. Instance A holds "auto" in memory; Instance B turns it "off" on disk before A fails over.
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            context.userDefaults.set("auto", forKey: AppPreferences.Keys.cleanupFallbackProvider)

            let prefsA = AppPreferences(isolation: context)
            prefsA.cloudASREnabled = true
            prefsA.cloudASRProvider = .openai
            prefsA.cleanupEnabled = false
            XCTAssertEqual(prefsA.cleanupFallbackProvider, "auto")

            let prefsB = AppPreferences(isolation: context)
            let modelA = AppModel(preferences: prefsA)
            modelA.captureDestination = { _ in FallbackCapturedTarget() }

            let transport = HostTrackingTransport()
            transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "down"])
            transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
                "candidates": [["content": ["parts": [["text": "不該送到"]]]]]
            ])
            modelA.cloudASRTransport = transport
            modelA.cloudASRKeyLookup = { $0 == .openai ? "k1" : ($0 == .gemini ? "k2" : "") }

            modelA.prepareDictation(mode: .smart)
            // Instance B turns backup off on disk right before A completes / fails over.
            prefsB.cleanupFallbackProvider = "off"

            await modelA.completeSyntheticCloudASRDictation(
                pcm16: pcm16Sample(),
                audioURL: try tempAudioFile(in: context),
                duration: 1.0,
                localFallbackTranscript: "本機結果"
            )
            XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
        }

        // 2. Recording starts with backup "off", then user turns "auto" on mid-recording -> this segment still does not failover.
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            let prefs = AppPreferences(isolation: context)
            prefs.cleanupEnabled = true
            prefs.cleanupProvider = .openai
            prefs.cleanupFallbackProvider = "off"

            let transport = HostTrackingTransport()
            transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "down"])
            transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
                "choices": [["message": ["content": "不該送到"]]]
            ])

            let model = AppModel(preferences: prefs)
            model.captureDestination = { _ in nil } // pasteWithoutCapture
            model.cleanupTransport = transport
            model.cleanupKeyLookup = { $0 == .openai ? "k1" : ($0 == .gemini ? "k2" : "") }

            model.prepareDictation(mode: .smart)
            prefs.cleanupFallbackProvider = "auto"

            await model.completeSyntheticDictation("錄音開始時關著備援的一段話")
            XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
        }
    }

    /// 審查建議第1、2項：部分還原只有 auto 卻沒有明確設定旗標、或異常殘值 " AUTO "，一律視為未同意並切回關閉。
    func testPartialRestoreAndCorruptedLegacyValueDoNotEnableBackup() throws {
        // Partial restore: upgradeHandled == true + "auto" without explicitlySet
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
            context.userDefaults.set(true, forKey: "utuvo.type.smart.fallbackUpgradeHandled")
            context.userDefaults.set("auto", forKey: AppPreferences.Keys.cleanupFallbackProvider)

            let prefs = AppPreferences(isolation: context)
            XCTAssertEqual(prefs.cleanupFallbackProvider, "off")
        }

        // Corrupted value " AUTO " on upgraded install
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
            context.userDefaults.set(" AUTO ", forKey: AppPreferences.Keys.cleanupFallbackProvider)

            let prefs = AppPreferences(isolation: context)
            XCTAssertEqual(prefs.cleanupFallbackProvider, "off")
            XCTAssertTrue(prefs.cleanupFallbackPromptPending)
        }
    }

    /// 審查第7項＋工單第5條：無法取回文字或錄音（Ask 失敗、無本機備案）時，絕不宣稱「沒有遺失」；有留錄音才說明留著重試。
    func testNoFalseNotLostClaimOnUnrecoverableOrAskFailures() async throws {
        // 1. Ask ("幫我寫") cloud failure: discards recording, never says "沒有遺失" / "preserved"
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
            context.userDefaults.set(AppLanguageChoice.traditionalChinese.rawValue, forKey: AppPreferences.Keys.appLanguage)
            let prefs = AppPreferences(isolation: context)
            prefs.cleanupProvider = .openai

            let transport = HostTrackingTransport()
            transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "down"])
            transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, bodyJSON: [
                "choices": [["message": ["content": "不該送到"]]]
            ])

            let model = AppModel(preferences: prefs)
            model.cleanupTransport = transport
            model.cleanupKeyLookup = { $0 == .openai ? "k1" : ($0 == .gemini ? "k2" : "") }
            model.prepareDictation(mode: .smart)
            model.setAskForTesting(selection: nil)

            await model.completeSyntheticCapture(audioURL: try tempAudioFile(in: context), duration: 1.0) {
                ("幫我寫一封信", nil)
            }
            XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
            XCTAssertTrue(prefs.historyRecords.isEmpty)
            XCTAssertFalse(model.statusMessage.contains("沒有遺失"), model.statusMessage)
            XCTAssertFalse(model.statusMessage.contains("preserved"), model.statusMessage)
        }

        // 2. Cloud ASR failure with no local transcript: recording saved for retry, never says "文字沒有遺失"
        do {
            let context = try IsolatedContext.make()
            defer { context.tearDown() }
            context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
            let prefs = AppPreferences(isolation: context)
            prefs.cloudASREnabled = true
            prefs.cloudASRProvider = .openai
            prefs.cleanupEnabled = false

            let transport = HostTrackingTransport()
            transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "down"])

            let model = AppModel(preferences: prefs)
            model.cloudASRTransport = transport
            model.cloudASRKeyLookup = { $0 == .openai ? "k1" : ($0 == .gemini ? "k2" : "") }
            model.prepareDictation(mode: .smart)
            await model.completeSyntheticCloudASRDictation(
                pcm16: pcm16Sample(),
                audioURL: try tempAudioFile(in: context),
                duration: 1.0,
                localFallbackTranscript: ""
            )
            XCTAssertEqual(transport.count(host: "generativelanguage.googleapis.com"), 0)
            let savedPath = try XCTUnwrap(prefs.historyRecords.first?.audioPath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: savedPath))
            XCTAssertFalse(model.statusMessage.contains("沒有遺失"), model.statusMessage)
        }
    }

    func testPauseSpeculationIsCancelledWhenSupersededAndNeverFailoversWhenOffAtStart() async throws {
        try await checkPause(start: "off", atFailure: "auto", cancel: true, expectedBackup: 0)
        try await checkPause(start: "off", atFailure: "auto", cancel: false, expectedBackup: 0)
    }

    func testPauseTurningBackupOffWhileCleanupInFlightBlocksFailover() async throws {
        try await checkPause(start: "auto", atFailure: "off", cancel: false, expectedBackup: 0)
    }

    func testPauseBackupOffThroughoutSendsOnlyToPrimary() async throws {
        try await checkPause(start: "off", atFailure: "off", cancel: false, expectedBackup: 0)
    }

    func testPauseBackupEnabledActuallySendsOneCleanupToSecondHost() async throws {
        try await checkPause(start: "auto", atFailure: "auto", cancel: false, expectedBackup: 1)
    }

    func testPauseSupersededEvenWithBackupEnabledWaitsForCancelledCleanup() async throws {
        try await checkPause(start: "auto", atFailure: "auto", cancel: true, expectedBackup: 0)
    }

    private func checkPause(start: String, atFailure: String, cancel: Bool, expectedBackup: Int) async throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }
        // 升級待提示時，即使開始為關也會備妥第二家的測試值，能抓到錯用新設定的問題。
        context.userDefaults.set(true, forKey: AppPreferences.Keys.cleanupEnabled)
        let prefs = AppPreferences(isolation: context)
        if start != "off" { prefs.cleanupFallbackProvider = start }
        prefs.cloudASREnabled = true
        prefs.cloudASRProvider = .openai
        prefs.cleanupProvider = .openai
        XCTAssertEqual(prefs.latestDiskFallbackSetting(), start)

        let text = "停頓時先辨識的文字"
        let transport = HostTrackingTransport()
        transport.enqueue(host: "api.openai.com", bodyJSON: ["text": text])
        transport.enqueue(host: "api.openai.com", status: 503, bodyJSON: ["error": "down"])
        transport.enqueue(host: "generativelanguage.googleapis.com", bodyJSON: [
            "choices": [["message": ["content": text]]]
        ])
        let arrived = expectation(description: "第一家的整理請求已進入攔截器")
        var held: CheckedContinuation<Void, Never>?
        transport.beforeReply = { call in
            guard held == nil, call.host == "api.openai.com", call.path == "/v1/chat/completions" else { return }
            await withCheckedContinuation { held = $0; arrived.fulfill() }
        }

        let model = AppModel(preferences: prefs)
        defer { model.cancelRecording() }
        model.cloudASRTransport = transport
        model.cleanupTransport = transport
        model.cloudASRKeyLookup = { $0 == .openai || $0 == .gemini ? "fixture" : "" }
        var loadedBackup = false
        model.cleanupKeyLookup = {
            if $0 == .gemini { loadedBackup = true }
            return $0 == .openai || $0 == .gemini ? "fixture" : ""
        }
        model.prepareDictation(mode: .smart)
        model.triggerPauseSpeculationForTesting(pcm: pcm16Sample())
        await fulfillment(of: [arrived], timeout: 3)
        transport.beforeReply = nil
        let reply = try XCTUnwrap(held)
        let replied = expectation(description: "攔截器已回503，包含取消後才返回的請求")
        var cancelledAtReply = false
        transport.afterReply = { call in
            if call.status == 503 {
                cancelledAtReply = Task.isCancelled
                replied.fulfill()
            }
        }
        XCTAssertTrue(model.isRecording)
        XCTAssertTrue(loadedBackup)
        XCTAssertEqual(transport.calls.map(\.path), ["/v1/audio/transcriptions", "/v1/chat/completions"])
        XCTAssertEqual(transport.calls.map(\.status), [200, nil])
        XCTAssertEqual(transport.calls.last?.userMessage, SmartCleanup.transcriptMessage(text))

        // 先切換，才讓主服務回503。取消時連已從model移除的舊任務及延遲的傳輸都要等完。
        if start != atFailure { prefs.cleanupFallbackProvider = atFailure }
        XCTAssertEqual(prefs.latestDiskFallbackSetting(), atFailure)
        let result = await model.finishPauseSpeculationForTesting(hasNewSpeech: cancel) { reply.resume() }
        await fulfillment(of: [replied], timeout: 3)
        XCTAssertEqual(cancelledAtReply, cancel)
        if cancel { XCTAssertFalse(model.hasActiveSpeculationForTesting) }
        let cleanup = try XCTUnwrap(result)
        XCTAssertEqual(cleanup.failoverEligibleFailure, !cancel && expectedBackup == 0)
        XCTAssertEqual(cleanup.text, expectedBackup == 1 ? text : nil)
        let backups = transport.calls.filter { $0.host != "api.openai.com" }
        XCTAssertEqual(transport.calls.prefix(2).map(\.status), [200, 503])
        XCTAssertEqual(transport.count(host: "api.openai.com"), 2)
        XCTAssertEqual(backups.map(\.host), Array(repeating: "generativelanguage.googleapis.com", count: expectedBackup))
        if expectedBackup == 1 {
            XCTAssertEqual(backups.first?.path, "/v1beta/openai/chat/completions")
            XCTAssertEqual(backups.first?.status, 200)
            XCTAssertEqual(backups.first?.userMessage, SmartCleanup.transcriptMessage(text))
        }
        print("停頓\(start)→\(atFailure) 取消=\(cancelledAtReply) 狀態=\(transport.calls.compactMap(\.status)) 其他主機=\(backups.count)")
    }
}
