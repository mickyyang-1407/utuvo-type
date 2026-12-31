import XCTest
import UTUVOTypeCore
@testable import UTUVOTypeApp

@MainActor
final class CloudUpgradeAppTests: XCTestCase {
    private final class SequencedMockTransport: CleanupTransport, @unchecked Sendable {
        private let lock = NSLock()
        nonisolated(unsafe) private var handlers: [String: [(URLRequest) -> (Int, Data)]] = [:]
        nonisolated(unsafe) private(set) var requests: [URLRequest] = []

        func enqueue(host: String, status: Int = 200, json: [String: Any]) {
            let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
            lock.lock(); defer { lock.unlock() }
            handlers[host, default: []].append { _ in (status, data) }
        }

        func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
            guard let url = request.url, let host = url.host else { throw URLError(.badURL) }
            let next: ((URLRequest) -> (Int, Data))? = lock.withLock {
                requests.append(request)
                guard var queue = handlers[host], !queue.isEmpty else { return nil }
                let item = queue.removeFirst()
                handlers[host] = queue
                return item
            }
            guard let next else { throw URLError(.cannotConnectToHost) }
            let (status, data) = next(request)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            return (data, response)
        }
    }

    private func pcmSamples(seconds: Double) -> [Float] {
        let count = Int(seconds * 16_000)
        return (0..<count).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000) * 0.25) }
    }

    private func pcmData(seconds quietHead: Double, voice: Double, quietTail: Double) -> Data {
        var data = Data()
        func append(_ v: Int16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
        for _ in 0..<Int(quietHead * 16_000) { append(0) }
        for i in 0..<Int(voice * 16_000) { append(Int16(sin(Double(i) * 2 * .pi * 440 / 16_000) * 8_000)) }
        for _ in 0..<Int(quietTail * 16_000) { append(0) }
        return data
    }

    func testCloudAudioEncoderKeepsShortClipsWavAndCompressesLongClipsToM4A() {
        let shortEncoded = CloudAudioEncoder.encode(pcmSamples(seconds: 1.5))
        XCTAssertFalse(shortEncoded.compressed)
        XCTAssertEqual(shortEncoded.filename, "audio.wav")
        XCTAssertEqual(shortEncoded.mimeType, "audio/wav")

        let longSamples = pcmSamples(seconds: 10.0)
        let wavBytes = WhisperAudio.wav(longSamples).count
        let longEncoded = CloudAudioEncoder.encode(longSamples)
        XCTAssertTrue(longEncoded.compressed)
        XCTAssertEqual(longEncoded.filename, "audio.m4a")
        XCTAssertEqual(longEncoded.mimeType, "audio/mp4")
        XCTAssertLessThan(Double(longEncoded.data.count), Double(wavBytes) * 0.30,
                          "10s WAV=\(wavBytes)B, M4A=\(longEncoded.data.count)B")
        NSLog("[CLOUD_UPGRADE_METRIC] 10s WAV=%d bytes, M4A=%d bytes (ratio=%.2f%%)",
              wavBytes, longEncoded.data.count, Double(longEncoded.data.count) * 100.0 / Double(wavBytes))
    }

    func testMacCloudASRGemini400RetryCodeFenceAndCompressedUpload() async throws {
        let transport = SequencedMockTransport()
        transport.enqueue(host: "generativelanguage.googleapis.com", status: 400, json: ["error": ["message": "thinkingBudget unsupported"]])
        transport.enqueue(host: "generativelanguage.googleapis.com", status: 200, json: [
            "candidates": [["content": ["parts": [["text": "```\n我们明天去录音室，谢谢大家收看！\n```"]]]]]
        ])
        let outcome = await MacCloudASR.transcribe(
            pcm16: pcmData(seconds: 0.2, voice: 3.0, quietTail: 0.2),
            language: "zh-TW",
            hotwords: ["Atmos"],
            outputScript: .traditional,
            key: "fake-gemini-key",
            provider: .gemini,
            transport: transport
        )
        XCTAssertEqual(outcome, .ok("我們明天去錄音室，"))
        XCTAssertEqual(transport.requests.count, 2)
        let firstBody = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(transport.requests[0].httpBody)) as? [String: Any])
        let firstGen = try XCTUnwrap(firstBody["generationConfig"] as? [String: Any])
        let firstThinking = try XCTUnwrap(firstGen["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(firstThinking["thinkingLevel"] as? String, "minimal")
        let parts = try XCTUnwrap(((firstBody["contents"] as? [[String: Any]])?.first?["parts"]) as? [[String: Any]])
        let inline = try XCTUnwrap(parts.last?["inline_data"] as? [String: Any])
        XCTAssertEqual(inline["mime_type"] as? String, "audio/mp4")

        let secondBody = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(transport.requests[1].httpBody)) as? [String: Any])
        let secondGen = try XCTUnwrap(secondBody["generationConfig"] as? [String: Any])
        XCTAssertNil(secondGen["thinkingConfig"])
    }

    /// 12-11：Transcribe 1 送專用模型、簡體回應轉成台灣繁體；400 照實失敗，不偷換成聊天模型重送。
    func testMacCloudASRGeminiTranscribe() async throws {
        let transport = SequencedMockTransport()
        transport.enqueue(host: "generativelanguage.googleapis.com", json: [
            "candidates": [["content": ["parts": [["text": "我们明天去录音室"]]]]]
        ])
        transport.enqueue(host: "generativelanguage.googleapis.com", status: 400, json: ["error": ["message": "bad"]])
        func run() async -> MacCloudASR.Outcome {
            await MacCloudASR.transcribe(pcm16: pcmData(seconds: 0.2, voice: 3.0, quietTail: 0.2), language: "zh-TW",
                                         hotwords: ["Atmos"], outputScript: .traditional, key: "fake-gemini-key",
                                         provider: .geminiTranscribe, transport: transport)
        }
        let ok = await run()
        XCTAssertEqual(ok, .ok("我們明天去錄音室"))
        XCTAssertEqual(transport.requests[0].url, GeminiTranscribe.endpoint)
        let failed = await run()
        XCTAssertEqual(failed, .failed("http:400"))
        XCTAssertEqual(transport.requests.count, 2, "失敗不換模型重送")
        XCTAssertEqual(MacCloudASR.Provider(rawValue: "gemini"), .gemini, "原本選 Gemini 的人不受影響")
        XCTAssertEqual(MacCloudASR.key(for: .geminiTranscribe, environment: ["UTUVO_TYPE_GEMINI_API_KEY": "k"]), "k", "跟 Gemini 同一把 key")
    }

    func testMacCloudASROnePassGeminiAndFailover() async throws {
        let onePassTransport = SequencedMockTransport()
        onePassTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, json: [
            "candidates": [["content": ["parts": [["text": "明天下午3點在錄音室對 Atmos 母帶。"]]]]]
        ])
        let onePass = await MacCloudASR.transcribeAndClean(
            pcm16: pcmData(seconds: 0.1, voice: 3.0, quietTail: 0.1),
            language: "zh-TW",
            hotwords: ["Atmos"],
            outputScript: .traditional,
            key: "fake-gemini-key",
            style: .concise,
            autoList: true,
            variant: .none,
            presetInstruction: "重點條列",
            transport: onePassTransport
        )
        XCTAssertEqual(onePass, .ok("明天下午3點在錄音室對 Atmos 母帶。"))

        let failoverTransport = SequencedMockTransport()
        failoverTransport.enqueue(host: "api.openai.com", status: 503, json: ["error": "overloaded"])
        failoverTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, json: [
            "candidates": [["content": ["parts": [["text": "備援辨識成功"]]]]]
        ])
        let outcome = await MacCloudASR.transcribe(
            pcm16: pcmData(seconds: 0.1, voice: 1.0, quietTail: 0.1),
            language: "zh-TW",
            hotwords: [],
            outputScript: .traditional,
            key: "fake-openai-key",
            provider: .openai,
            transport: failoverTransport,
            fallbackProviders: [(.gemini, "fake-gemini-key")]
        )
        XCTAssertEqual(outcome, .ok("備援辨識成功"))
        XCTAssertEqual(failoverTransport.requests.map(\.url?.host),
                       ["api.openai.com", "generativelanguage.googleapis.com"])
    }

    func testSmartCleanupGeminiMinimal400RetryFailoverAndPresets() async throws {
        XCTAssertEqual(SmartCleanup.Provider.gemini.defaultModel, "gemini-3.5-flash-lite")
        XCTAssertEqual(SmartCleanup.Provider.gemini.extraBody["reasoning_effort"] as? String, "minimal")
        XCTAssertEqual(SmartCleanup.Provider.groq.extraBody["reasoning_effort"] as? String, "low")

        let retryTransport = SequencedMockTransport()
        retryTransport.enqueue(host: "generativelanguage.googleapis.com", status: 400, json: ["error": "bad param"])
        retryTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, json: [
            "choices": [["message": ["content": "我們明天下午三點開會。"]]]
        ])
        let retried = await SmartCleanup.clean(
            "嗯我們明天下午三點開會",
            config: CleanupConfig(enabled: true, provider: .gemini, customEndpoint: "", customModel: "",
                                  language: "zh-TW", personal: [:], enabledPacks: [],
                                  style: .concise, fallbackProvider: "off", presetInstruction: "整理成簡短電子郵件"),
            transport: retryTransport,
            credentialLookup: { $0 == .gemini ? "fake-gemini-key" : "" }
        )
        XCTAssertEqual(retried, "我們明天下午三點開會。")
        XCTAssertEqual(retryTransport.requests.count, 2)
        let body1 = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(retryTransport.requests[0].httpBody)) as? [String: Any])
        let body2 = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(retryTransport.requests[1].httpBody)) as? [String: Any])
        XCTAssertEqual(body1["reasoning_effort"] as? String, "minimal")
        XCTAssertNil(body2["reasoning_effort"])
        let systemPrompt = ((body1["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        XCTAssertTrue(systemPrompt.contains("整理成簡短電子郵件"))

        // 429 on OpenAI fails over to Gemini when auto failover is enabled and both keys exist.
        let failoverTransport = SequencedMockTransport()
        failoverTransport.enqueue(host: "api.openai.com", status: 429, json: ["error": "rate limit"])
        failoverTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, json: [
            "choices": [["message": ["content": "備援整理成功。"]]]
        ])
        let log = InMemoryCleanupLog()
        let backedUp = await SmartCleanup.clean(
            "嗯備援整理成功",
            config: CleanupConfig(enabled: true, provider: .openai, customEndpoint: "", customModel: "",
                                  language: "zh-TW", personal: [:], enabledPacks: [],
                                  style: .concise, fallbackProvider: "auto"),
            transport: failoverTransport,
            credentialLookup: {
                switch $0 {
                case .openai: return "fake-openai-key"
                case .gemini: return "fake-gemini-key"
                default: return ""
                }
            },
            log: log
        )
        XCTAssertEqual(backedUp, "備援整理成功。")
        XCTAssertEqual(log.allEntries().last?.outcome, "ok:fallback(gemini)")

        // Fidelity rejection must NOT fail over to another provider.
        let rejectTransport = SequencedMockTransport()
        rejectTransport.enqueue(host: "api.openai.com", status: 200, json: [
            "choices": [["message": ["content": "會議金額 999 元"]]]
        ])
        rejectTransport.enqueue(host: "generativelanguage.googleapis.com", status: 200, json: [
            "choices": [["message": ["content": "會議金額 123 元"]]]
        ])
        let rejected = await SmartCleanup.clean(
            "會議金額 123 元",
            config: CleanupConfig(enabled: true, provider: .openai, customEndpoint: "", customModel: "",
                                  language: "zh-TW", personal: [:], enabledPacks: [],
                                  style: .concise, fallbackProvider: "auto"),
            transport: rejectTransport,
            credentialLookup: {
                switch $0 {
                case .openai: return "fake-openai-key"
                case .gemini: return "fake-gemini-key"
                default: return ""
                }
            }
        )
        XCTAssertNil(rejected)
        XCTAssertEqual(rejectTransport.requests.count, 1)
    }

    func testPreferencesPersistenceUndoLastDictationAndBetterMicSuggestion() async throws {
        let context = try IsolatedContext.make(); defer { context.tearDown() }
        let prefs = AppPreferences(isolation: context)
        XCTAssertFalse(prefs.cloudOnePassCleanup)
        XCTAssertEqual(prefs.cleanupFallbackProvider, "off")
        XCTAssertEqual(prefs.activeCleanupPresetID, "default")

        prefs.cloudOnePassCleanup = true
        prefs.cleanupFallbackProvider = "gemini"
        let custom = CleanupPreset(id: "custom-meeting", name: "會議紀錄", nameEn: "Meeting", instruction: "分成決定與待辦", isBuiltIn: false)
        prefs.saveCustomCleanupPreset(custom)
        prefs.activeCleanupPresetID = custom.id

        let reloaded = AppPreferences(isolation: context)
        XCTAssertTrue(reloaded.cloudOnePassCleanup)
        XCTAssertEqual(reloaded.cleanupFallbackProvider, "gemini")
        XCTAssertEqual(reloaded.activeCleanupPreset, custom)

        reloaded.removeCustomCleanupPreset(id: custom.id)
        XCTAssertEqual(reloaded.activeCleanupPresetID, "default")

        let model = AppModel(preferences: reloaded)
        var currentPID: Int32? = 42
        var undoCalls = 0
        model.frontmostPIDProvider = { currentPID }
        model.undoLastPasteHandler = { pid in
            undoCalls += 1
            return pid == 42
        }
        model.recordUndoableDeliveryForTesting(pid: 42, text: "測試貼上")
        XCTAssertTrue(model.canUndoLastDictation)
        currentPID = 99
        XCTAssertFalse(model.undoLastDictation(), "切換到別的 App 時不能亂按 ⌘Z")
        XCTAssertFalse(model.canUndoLastDictation)
        XCTAssertEqual(undoCalls, 0)

        model.recordUndoableDeliveryForTesting(pid: 42, text: "測試貼上")
        currentPID = 42
        XCTAssertTrue(model.undoLastDictation())
        XCTAssertFalse(model.canUndoLastDictation)
        XCTAssertEqual(undoCalls, 1)

        let builtIn = MicrophoneCandidate(uid: "builtin", name: "MacBook Pro Microphone", transport: .builtIn, isDefault: true)
        let airpods = MicrophoneCandidate(uid: "bt", name: "AirPods Pro", transport: .bluetooth, isDefault: false)
        let shure = MicrophoneCandidate(uid: "usb-mv7", name: "Shure MV7", transport: .usb, isDefault: false)
        XCTAssertEqual(AudioDeviceCatalog.betterMicrophoneSuggestion(currentUID: "", candidates: [builtIn, airpods, shure]), shure)
        XCTAssertEqual(AudioDeviceCatalog.betterMicrophoneSuggestion(currentUID: "bt", candidates: [builtIn, airpods, shure]), shure)
        XCTAssertNil(AudioDeviceCatalog.betterMicrophoneSuggestion(currentUID: "usb-mv7", candidates: [builtIn, airpods, shure]))
    }
}
