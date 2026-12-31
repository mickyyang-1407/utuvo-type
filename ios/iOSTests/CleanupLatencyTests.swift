import XCTest
@testable import UTUVOTypeiOS
import UTUVOTypeCore

@MainActor
final class CleanupLatencyTests: XCTestCase {
    private nonisolated static let input = "我們明天下午三點開會"
    /// 模型回「三點」；輸出與先貼出的本機版同一套數字格式（2026-09-24 起整理結果也過 normalizeNumbers）。
    private nonisolated static let output = "我們明天下午3:00開會。"
    private nonisolated static func config(_ provider: SmartCleanup.Provider = .gemini) -> SmartCleanup.Configuration {
        .init(enabled: true, provider: provider, endpoint: "https://synthetic.invalid/cleanup", model: "fixture-model", key: "fixture-key")
    }
    private nonisolated static func response(_ request: URLRequest, code: Int = 200) -> (Data, URLResponse) {
        let data = Data(#"{"choices":[{"message":{"content":"我們明天下午三點開會。"}}]}"#.utf8)
        return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
    private nonisolated static func ignoreCancellation(_ milliseconds: Int) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { continuation.resume() }
        }
    }

    func testGroqCorrectionIsFinalizedBeforeDelivery() async {
        let raw = "我昨天是要四點不對不對三點出發"
        let result = await SmartCleanup.finalize(raw, language: "zh-TW", configuration: { Self.config(.groq) },
            terms: { _ in [] }, transport: { request in
                let data = Data(#"{"choices":[{"message":{"content":"我昨天是要三點出發"}}]}"#.utf8)
                return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }, onDevice: { _, _ in XCTFail("Successful Groq must not fall back"); return raw }, log: { _, _, _, _ in })
        XCTAssertEqual(result, "我昨天是要3:00出發")
    }

    func testCloudTimeoutStillGetsIndependentFullLocalPolish() async {
        let result = await SmartCleanup.finalize(Self.input, language: "zh-TW", configuration: { Self.config(.groq) },
            terms: { _ in [] }, transport: { request in
                await Self.ignoreCancellation(100)
                return Self.response(request)
            }, onDevice: { _, _ in "我們明天下午三點開會。" }, log: { _, _, _, _ in }, cloudTimeout: 0.02)
        XCTAssertEqual(result, Self.output)
    }

    func testForcedLocalNeverUsesCloudEvenWithStoredCredential() async {
        let result = await SmartCleanup.finalize(Self.input, language: "zh-TW", forceLocal: true,
            configuration: { Self.config(.groq) }, terms: { _ in [] },
            transport: { _ in XCTFail("Local mode must not transmit text"); throw CancellationError() },
            onDevice: { _, _ in "我們明天下午三點開會。" }, log: { _, _, _, _ in })
        XCTAssertEqual(result, Self.output)
    }

    func testUnavailableLocalPreservesRawAndLogsFallback() async {
        let state = CleanupFixtureState()
        let result = await SmartCleanup.finalize(Self.input, language: "zh-TW", forceLocal: true,
            configuration: { Self.config() }, terms: { _ in [] },
            transport: { _ in XCTFail("Local mode must not transmit text"); throw CancellationError() },
            onDevice: nil, log: { outcome, _, _, _ in state.log(outcome) })
        XCTAssertEqual(result, Self.input)
        XCTAssertEqual(state.logs, ["raw-fallback"])
    }

    func testCancelledFinalizeDoesNotDeliverOrStartLocalFallback() async {
        let state = CleanupFixtureState()
        let task = Task {
            await SmartCleanup.finalize(Self.input, language: "zh-TW", configuration: { Self.config() },
                terms: { _ in [] }, transport: { request in
                    state.request(request)
                    await Self.ignoreCancellation(150)
                    return Self.response(request)
                }, onDevice: { _, _ in state.fallback(); return Self.input }, log: { _, _, _, _ in })
        }
        while state.requests.isEmpty { await Task.yield() }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(state.fallbacks, 0)
    }

    func testCandidatesAreNotCountedAsDelivered() {
        let summary = SmartLog.summary([["outcome": "candidate"], ["outcome": "local:candidate"], ["outcome": "delivered"]])
        XCTAssertEqual(summary.ok, 1)
        XCTAssertEqual(summary.failed, 0)
    }

    func testSuccessPreservesProviderModelPromptAndOutput() async throws {
        let state = CleanupFixtureState()
        let result = await SmartCleanup.clean(Self.input, language: "zh-TW", configuration: { Self.config(.groq) }, terms: { _ in state.hint(); return ["合成專名"] }, transport: { request in
            state.request(request)
            return Self.response(request)
        }, normalize: { text, _ in text }, log: { outcome, _, _, _ in state.log(outcome) })
        XCTAssertEqual(result, Self.output)
        XCTAssertEqual(state.hints, 1)
        XCTAssertEqual(state.requests.count, 1)
        let request = try XCTUnwrap(state.requests.first)
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! [String: Any]
        XCTAssertEqual(body["model"] as? String, "fixture-model")
        XCTAssertEqual(body["reasoning_effort"] as? String, "low")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
        let messages = body["messages"] as! [[String: String]]
        // 指示＝v3 原文套上「自動條列」設定（2026-10-19，預設開）。
        XCTAssertEqual(messages[0]["content"], CleanupPromptRules.apply(SmartCleanup.instructions, autoList: SmartCleanup.autoListEnabled) + "\n這位使用者常用的專有名詞（逐字稿裡聽起來像的，就改成這個寫法）：合成專名")
        XCTAssertEqual(state.logs, ["candidate"])
    }

    func testSlowPreprocessingConsumesWholeBudgetWithoutRequest() async {
        let state = CleanupFixtureState(), start = ContinuousClock.now
        let result = await SmartCleanup.clean(Self.input, language: "zh-TW", timeout: 0.08, configuration: { Self.config() }, terms: { _ in
            await Self.ignoreCancellation(200); return ["合成"]
        }, transport: { request in state.request(request); return Self.response(request) }, normalize: { text, _ in text }, log: { outcome, _, _, _ in state.log(outcome) })
        XCTAssertNil(result)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(170))
        await Self.ignoreCancellation(230)
        XCTAssertEqual(state.requests.count, 0)
        XCTAssertEqual(state.logs.count, 1, "Late preparation must not append another log")
    }

    func testHTTP503ReturnsPromptlyWithoutBusyRetry() async {
        let state = CleanupFixtureState(), start = ContinuousClock.now
        let result = await SmartCleanup.clean(Self.input, language: "zh-TW",
            configuration: { Self.config() }, terms: { _ in state.hint(); return [] },
            transport: { request in
                state.request(request)
                return Self.response(request, code: 503)
            }, normalize: { text, _ in text }, log: { outcome, _, _, _ in state.log(outcome) })
        XCTAssertNil(result)
        XCTAssertEqual(state.requests.count, 1, "Background cleanup must not retry a busy provider")
        XCTAssertEqual(state.hints, 1)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(250))
        XCTAssertEqual(state.logs, ["http(503)"])
    }

    func testHTTP400ResendUsesRemainingBudgetAndOneHintBuild() async {
        let state = CleanupFixtureState(), start = ContinuousClock.now
        let result = await SmartCleanup.clean(Self.input, language: "zh-TW", timeout: 0.15, configuration: { Self.config() }, terms: { _ in state.hint(); return ["合成"] }, transport: { request in
            let number = state.request(request)
            await Self.ignoreCancellation(number == 1 ? 60 : 240)
            return Self.response(request, code: number == 1 ? 400 : 200)
        }, normalize: { text, _ in text }, log: { _, _, _, _ in })
        XCTAssertNil(result)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(240))
        XCTAssertEqual(state.hints, 1)
        XCTAssertEqual(state.requests.count, 2)
        if state.requests.count == 2 {
            XCTAssertLessThan(state.requests[1].timeoutInterval, state.requests[0].timeoutInterval - 0.03)
            let second = try? JSONSerialization.jsonObject(with: state.requests[1].httpBody!) as? [String: Any]
            XCTAssertNil(second?["reasoning_effort"])
        }
        await Self.ignoreCancellation(260)
    }

    func testParentCancellationReturnsWithoutLateLogOrFallback() async {
        let state = CleanupFixtureState()
        let task = Task {
            await SmartCleanup.finalize(Self.input, language: "zh-TW", configuration: { Self.config() },
                terms: { _ in [] }, transport: { request in
                    state.request(request); await Self.ignoreCancellation(250); return Self.response(request)
                }, onDevice: { _, _ in state.fallback(); return Self.input },
                log: { outcome, _, _, _ in state.log(outcome) })
        }
        while state.requests.isEmpty { await Task.yield() }
        let start = ContinuousClock.now
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(100))
        await Self.ignoreCancellation(300)
        XCTAssertTrue(state.logs.isEmpty)
        XCTAssertEqual(state.fallbacks, 0)
    }

    func testLocalTimeoutReturnsRawOnceWithinItsOwnBudget() async {
        let state = CleanupFixtureState(), start = ContinuousClock.now
        let result = await SmartCleanup.finalize(Self.input, language: "zh-TW", forceLocal: true,
            configuration: { Self.config() }, terms: { _ in [] },
            transport: { _ in XCTFail("Local attempt must not use transport"); throw CancellationError() },
            onDevice: { _, _ in await Self.ignoreCancellation(200); return Self.input },
            log: { outcome, _, _, _ in state.log(outcome) }, localTimeout: 0.08)
        XCTAssertEqual(result, Self.input)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(180))
        await Self.ignoreCancellation(220)
        XCTAssertEqual(state.logs, ["local:timeout", "raw-fallback"])
    }

    func testSameSessionSegmentsPublishButCanceledGenerationCannotReuseIdenticalText() async {
        let owner = CleanupTaskOwner()
        var published: [String] = []
        for delay in [20, 40] {
            owner.start(id: UUID(), work: { await Self.ignoreCancellation(delay); return "segment-\(delay)" }, apply: { if let value = $0 { published.append(value) } })
        }
        await Self.ignoreCancellation(70)
        XCTAssertEqual(Set(published), ["segment-20", "segment-40"])
        let reusedID = UUID()
        owner.start(id: reusedID, work: { await Self.ignoreCancellation(100); return "identical-old" }, apply: { if let value = $0 { published.append(value) } })
        owner.cancelAll()
        owner.start(id: reusedID, work: { "identical-new" }, apply: { if let value = $0 { published.append(value) } })
        let canceledID = UUID()
        owner.start(id: canceledID, work: { await Self.ignoreCancellation(50); return "canceled" }, apply: { if let value = $0 { published.append(value) } })
        owner.cancel(id: canceledID)
        await Self.ignoreCancellation(140)
        XCTAssertEqual(published.filter { $0.hasPrefix("identical") }, ["identical-new"])
        XCTAssertFalse(published.contains("canceled"))
        XCTAssertEqual(owner.pendingCount, 0)
    }
}

private final class CleanupFixtureState: @unchecked Sendable {
    private let lock = NSLock()
    private var hintCount = 0, fallbackCount = 0
    private var sent: [URLRequest] = [], outcomes: [String] = []
    var hints: Int { lock.withLock { hintCount } }
    var fallbacks: Int { lock.withLock { fallbackCount } }
    var requests: [URLRequest] { lock.withLock { sent } }
    var logs: [String] { lock.withLock { outcomes } }
    func hint() { lock.withLock { hintCount += 1 } }
    func fallback() { lock.withLock { fallbackCount += 1 } }
    @discardableResult func request(_ request: URLRequest) -> Int { lock.withLock { sent.append(request); return sent.count } }
    func log(_ outcome: String) { lock.withLock { outcomes.append(outcome) } }
}


extension CleanupLatencyTests {
    func testRevisedAppointmentAndSequencedTasksReachKeyboardWithoutModel() async throws {
        let samples = [
            ("原本週二晚上七點碰面喔不對改週四晚上八點舊邀請先不要取消", "週四晚上 8 點碰面，舊邀請先不要取消"),
            ("原本週二晚上七點碰面喔，不對改週四晚上八點，舊邀請先不要取消。", "週四晚上 8 點碰面，舊邀請先不要取消。"),
            ("有三件事情想麻煩你先把字幕對好再匯出直式版本最後寄預覽連結你可不可以幫我看一下片尾有沒有黑畫面", "有三件事情想麻煩你：\n1. 把字幕對好\n2. 匯出直式版本\n3. 寄預覽連結\n你可不可以幫我看一下片尾有沒有黑畫面？")
        ]
        let keyboard = TextPipeline(dictionary: [:], latinTerms: [])
        for (source, expected) in samples {
            let value = await SmartCleanup.finalize(source, language: "zh-TW", autoList: true,
                configuration: { Self.config() }, terms: { _ in [] },
                transport: { _ in XCTFail("明確的改約或工作清單應直接完成"); throw CancellationError() },
                onDevice: nil, log: { _, _, _, _ in })
            XCTAssertEqual(keyboard.clean(try XCTUnwrap(value)).output, expected)
        }
        XCTAssertNil(Normalizer.correctedAppointment("週二晚上七點碰面先不要改週四晚上八點"))
        XCTAssertNil(OutputShape.declaredTaskList("有三件事情想麻煩你先把字幕對好再匯出直式版本"))
        XCTAssertNil(OutputShape.declaredTaskList("我先買車票再去車站最後搭車回家"))
    }

    func testSpokenPackingListThroughCleanupAndKeyboard() async throws {
        let source = "明天錄音要帶耳機、譜架、總譜、節拍器，還有踏板。"
        let expected = "明天錄音要帶：\n1. 耳機\n2. 譜架\n3. 總譜\n4. 節拍器\n5. 還有踏板。"
        let config = SmartCleanup.Configuration(enabled: true, provider: .claude, endpoint: "", model: "", key: "")
        for enabled in [true, false] {
            let value = await SmartCleanup.finalize(source, language: "zh-TW", autoList: enabled,
                configuration: { config }, onDevice: nil, log: { _, _, _, _ in })
            XCTAssertEqual(value, enabled ? expected : source)
            let keyboard = TextPipeline(dictionary: [:], latinTerms: [])
            XCTAssertEqual(keyboard.clean(try XCTUnwrap(value)).output, enabled ? expected : source)
        }
    }

    func testListOnlyFallbackAndOptOutKeepKordanRequestsUntouched() async throws {
        let source = "明天要錄音第一個我們要帶耳機，二、普價、三、總普、四、節拍器、五、還有踏板。有沒有聽到？"
        let expected = "明天要錄音：\n1. 我們要帶耳機\n2. 普價\n3. 總普\n4. 節拍器\n5. 還有踏板。有沒有聽到？"
        let config = SmartCleanup.Configuration(enabled: true, provider: .claude, endpoint: "https://fixture.invalid/v1/chat/completions", model: "fixture-model", key: "")
        for enabled in [true, false] {
            let result = await SmartCleanup.finalize(source, language: "zh-TW", autoList: enabled,
                configuration: { config }, terms: { _ in [] },
                transport: { _ in XCTFail("No cloud key: no request"); throw CancellationError() },
                onDevice: nil, log: { _, _, _, _ in })
            XCTAssertEqual(result, enabled ? expected : source)
        }
        let disabled = SmartCleanup.Configuration(enabled: false, provider: config.provider, endpoint: config.endpoint, model: config.model, key: "")
        let result = await SmartCleanup.finalize(source, language: "zh-TW", autoList: true, configuration: { disabled }, onDevice: nil, log: { _, _, _, _ in })
        XCTAssertEqual(result, source)
    }

    func testListOnlyModelCandidateUsesExactOriginalRequest() async throws {
        let source = "明天要帶 1.耳機 2.腳架"
        let config = SmartCleanup.Configuration(enabled: true, provider: .claude, endpoint: "https://fixture.invalid/v1/chat/completions", model: "fixture-model", key: "fixture-key")
        let result = await SmartCleanup.finalize(source, language: "zh-TW", autoList: true,
            configuration: { config }, terms: { _ in [] }, transport: { request in
                let body = try XCTUnwrap(request.httpBody)
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(json["model"] as? String, "fixture-model")
                let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
                XCTAssertTrue(messages.last?["content"]?.contains(source) == true)
                let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": source]]]])
                return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }, onDevice: nil, log: { _, _, _, _ in })
        XCTAssertEqual(result, "明天要帶：\n1. 耳機\n2. 腳架")
    }
}
