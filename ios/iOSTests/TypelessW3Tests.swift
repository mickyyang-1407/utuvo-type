import XCTest
@testable import UTUVOTypeiOS
import UTUVOTypeCore

/// 對齊 Typeless 行動鍵盤（wave 3）的純邏輯。
final class TypelessW3Tests: XCTestCase {
    func testRecordingLimitMatchesTypeless() {
        XCTAssertEqual(RecordingLimit.maxSeconds, 540)      // 9 分鐘
        XCTAssertEqual(RecordingLimit.warningSeconds, 480)  // 最後 1 分鐘開始倒數
    }

    func testCountdownOnlyInLastMinute() {
        XCTAssertNil(RecordingLimit.remaining(elapsed: 0))
        XCTAssertNil(RecordingLimit.remaining(elapsed: 479.9))
        XCTAssertEqual(RecordingLimit.remaining(elapsed: 480), 60)
        XCTAssertEqual(RecordingLimit.remaining(elapsed: 480.2), 60)   // 無條件進位，不會一進倒數就顯示 0:59
        XCTAssertEqual(RecordingLimit.remaining(elapsed: 539.5), 1)
        XCTAssertEqual(RecordingLimit.remaining(elapsed: 600), 0)      // 超過上限不出現負數
    }

    func testCountdownWithShortenedLimit() {
        XCTAssertNil(RecordingLimit.remaining(elapsed: 10, max: 18, warning: 16))
        XCTAssertEqual(RecordingLimit.remaining(elapsed: 16, max: 18, warning: 16), 2)
    }

    func testClockFormat() {
        XCTAssertEqual(RecordingLimit.clock(60), "1:00")
        XCTAssertEqual(RecordingLimit.clock(9), "0:09")
        XCTAssertEqual(RecordingLimit.clock(0), "0:00")
    }

    /// 舊版主 app 寫的狀態檔沒有 notice 欄位：新鍵盤照樣讀得到（版本混用時不能整份讀不到）。
    func testStateWithoutNoticeStillDecodes() throws {
        let old = #"{"phase":"ready","heartbeat":0,"partial":"","final":"好"}"#
        let state = try JSONDecoder().decode(VoiceBridge.State.self, from: Data(old.utf8))
        XCTAssertEqual(state.final, "好")
        XCTAssertNil(state.notice)
        var withNotice = state
        withNotice.notice = "雲端辨識沒回應"
        let round = try JSONDecoder().decode(VoiceBridge.State.self, from: JSONEncoder().encode(withNotice))
        XCTAssertEqual(round.notice, "雲端辨識沒回應")
    }

    // MARK: - 整理風格（精簡＝寬鬆把關，忠實＝Kordan 嚴格把關）

    private func fakeReply(_ content: String) -> SmartCleanup.Transport {
        { request in
            let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func run(_ text: String, reply: String, style: SmartCleanup.Style) async -> String? {
        let provider = SmartCleanup.Provider.claude
        let config = SmartCleanup.Configuration(enabled: true, provider: provider, endpoint: provider.endpoint,
                                                model: provider.defaultModel, key: "test-key", style: style)
        return await SmartCleanup.clean(text, language: "zh-TW", timeout: 5, dictionary: [:], configuration: { config },
                                        terms: { _ in [] }, transport: fakeReply(reply), onDevice: nil,
                                        log: { _, _, _, _ in })
    }

    func testStyleDefaultsToConciseAndKeepsKordanPromptForFaithful() {
        XCTAssertEqual(SmartCleanup.baseInstructions(style: .faithful, autoList: true),
                       CleanupPromptRules.apply(SmartCleanup.instructions, autoList: true))
        XCTAssertTrue(SmartCleanup.baseInstructions(style: .concise, autoList: true).contains("1. 2. 3."))
        XCTAssertTrue(SmartCleanup.baseInstructions(style: .concise, autoList: true).contains("徹底處理近距離與跨句改口"))
        XCTAssertTrue(SmartCleanup.baseInstructions(style: .concise, autoList: true).contains("自然微調語氣與排版"))
        XCTAssertFalse(SmartCleanup.baseInstructions(style: .concise, autoList: false).contains(SmartCleanup.conciseListRule))
    }
}

final class StopLatencyLogTests: XCTestCase {
    func testMedianCountAndEarlyKeepLastTwenty() {
        let defaults = UserDefaults(suiteName: "StopLatencyLogTests")!
        defaults.removePersistentDomain(forName: "StopLatencyLogTests")
        XCTAssertNil(StopLatencyLog.summary(defaults: defaults))
        StopLatencyLog.record(ms: 900, early: true, defaults: defaults)
        StopLatencyLog.record(ms: 1500, early: false, defaults: defaults)
        StopLatencyLog.record(ms: 1200, early: true, defaults: defaults)
        XCTAssertEqual(StopLatencyLog.summary(defaults: defaults), .init(medianMs: 1200, count: 3, early: 2))
        StopLatencyLog.record(ms: 100, early: false, defaults: defaults)
        XCTAssertEqual(StopLatencyLog.summary(defaults: defaults)?.medianMs, 1050)
        for _ in 0..<30 { StopLatencyLog.record(ms: 500, early: true, defaults: defaults) }
        XCTAssertEqual(StopLatencyLog.summary(defaults: defaults), .init(medianMs: 500, count: 20, early: 20))
        defaults.removePersistentDomain(forName: "StopLatencyLogTests")
    }
}

/// 打字鍵盤增刪排序（對齊 Typeless 的 Keyboards）。
final class TypingSurfacesTests: XCTestCase {
    typealias K = TypingSurfaces.Kind

    func testDefaultsKeepTodaysOrderAndAllOn() {
        let d = UserDefaults(suiteName: "TypingSurfacesTests")!
        d.removePersistentDomain(forName: "TypingSurfacesTests")
        XCTAssertEqual(TypingSurfaces.enabled(d), [.english, .hant, .hans])
        TypingSurfaces.save(order: [.hant, .english, .hans], off: [.english], to: d)
        XCTAssertEqual(TypingSurfaces.order(d), [.hant, .english, .hans])
        XCTAssertEqual(TypingSurfaces.enabled(d), [.hant, .hans])
        d.removePersistentDomain(forName: "TypingSurfacesTests")
    }

    func testOrderSurvivesJunkDuplicatesAndMissingKinds() {
        XCTAssertEqual(TypingSurfaces.normalizedOrder(["hans", "bogus", "hans", "hant"]), [.hans, .hant, .english])
        XCTAssertEqual(TypingSurfaces.normalizedOrder(nil), [.english, .hant, .hans])
        XCTAssertEqual(TypingSurfaces.split(" hant, ,hans "), ["hant", "hans"])
    }

    func testSwipeCyclesVoiceThenEnabledOnly() {
        let on: [K] = [.hant]   // 只用注音的台灣使用者：語音 ⇄ 繁，不再滑過 EN 和 简
        XCTAssertEqual(TypingSurfaces.next(after: nil, enabled: on, step: 1), .hant)
        XCTAssertNil(TypingSurfaces.next(after: .hant, enabled: on, step: 1))
        XCTAssertEqual(TypingSurfaces.next(after: nil, enabled: on, step: -1), .hant)
        let all: [K] = [.hans, .english]
        XCTAssertEqual(TypingSurfaces.next(after: nil, enabled: all, step: 1), .hans)
        XCTAssertEqual(TypingSurfaces.next(after: .hans, enabled: all, step: 1), .english)
        XCTAssertNil(TypingSurfaces.next(after: .english, enabled: all, step: 1))
        XCTAssertEqual(TypingSurfaces.next(after: nil, enabled: all, step: -1), .english)
        // 目前那個剛被關掉：當作在語音
        XCTAssertEqual(TypingSurfaces.next(after: .hant, enabled: all, step: 1), .hans)
        // 全部關掉：只剩語音
        XCTAssertNil(TypingSurfaces.next(after: nil, enabled: [], step: 1))
    }

    func testLayoutKeyAndVoiceRows() {
        XCTAssertEqual(TypingSurfaces.nextTyping(after: .hant, enabled: [.hant]), .hant)
        XCTAssertEqual(TypingSurfaces.nextTyping(after: .hans, enabled: [.english, .hans]), .english)
        for count in 0...3 {
            let keys = Array(1..<(count + 1))
            for globe: Int? in [nil, 0] {
                let rows = TypingSurfaces.voiceRows(keys, globe: globe, emoji: -1)
                let grid = rows.top + rows.bottom
                XCTAssertEqual(grid.filter { $0 > 0 }, keys)
                XCTAssertEqual(grid.filter { $0 == -1 }.count, rows.emojiInToolbar ? 0 : 1)
                XCTAssertEqual(rows.emojiInToolbar, globe != nil && count == 3)
                if let globe { XCTAssertEqual(rows.bottom.first, globe) }
                XCTAssertLessThanOrEqual(rows.top.count, 2)
                XCTAssertLessThanOrEqual(rows.bottom.count, 2)
            }
        }
    }
}
