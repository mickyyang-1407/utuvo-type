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

    /// 真人錄音 lp01：Claude 整理成清單、修了「人生→人聲」「付→附」。精簡放行，忠實（Kordan）照舊擋下。
    func testConciseAcceptsListAndHomophoneFixes() async {
        let raw = "這次案子分成三個部分,第一個部分是前期的素材整理,主要把客戶給的Multi-Track收進來,然後檢查每一軌的完整性。另外第二個部分是實際的混音,這部分大概會花三天,重點在於人生的空間感。總之交付的時候記得付一份Mixing Note"
        let reply = "這次案子分成三個部分：\n1. 前期素材整理，主要把客戶給的 Multi-Track 收進來，並檢查每一軌的完整性\n2. 實際混音，大概會花三天，重點在於人聲的空間感\n交付時記得附一份 Mixing Note。"
        let concise = await run(raw, reply: reply, style: .concise)
        XCTAssertNotNil(concise)
        XCTAssertTrue(concise?.contains("人聲") == true)
        let faithful = await run(raw, reply: reply, style: .faithful)
        XCTAssertNil(faithful, "忠實（Kordan 版）應該維持原本的嚴格把關")
    }

    /// 精簡照樣擋：模型回答了問題、數字被改、人稱被翻轉、禁止／否定被刪掉；忠實模式不受影響。
    func testConciseStillBlocksAnswersNumbersAndPerson() async {
        let answered = await run("你能不能幫我確認一下檔案是不是最新版?",
                                 reply: "我沒辦法確認你的檔案是不是最新版，我看不到你的電腦。", style: .concise)
        XCTAssertNil(answered)
        let number = await run("總共是1250塊先付三成當定金", reply: "總共是1,520塊，先付三成當定金。", style: .concise)
        XCTAssertNil(number)
        let person = await run("我這邊沒有收到你的檔案", reply: "你那邊沒有收到我的檔案。", style: .concise)
        XCTAssertNil(person)
        let dropped = await run("這版不要送給客戶", reply: "這版要送給客戶。", style: .concise)
        XCTAssertNil(dropped)
        let droppedInCompound = await run("週五下午三點……不對，週六三點。檔名是Final V4，舊版先不要寄。",
                                          reply: "週六三點。檔名是 Final V4，舊版先要寄。", style: .concise)
        XCTAssertNil(droppedInCompound)
        let kept = await run("舊版先不要寄", reply: "舊版先不要寄。", style: .concise)
        XCTAssertEqual(kept, "舊版先不要寄。")
        let faithfulKept = await run("這版不要送給客戶", reply: "這版，不要送給客戶。", style: .faithful)
        XCTAssertEqual(faithfulKept, "這版，不要送給客戶。")
    }

    /// 真人錄音 nd05：「30萬…10萬5」整理後照抄，精簡不能誤擋。
    func testConciseAcceptsTenThousandUnits() async {
        let out = await run("預算是30萬,第二期先付10萬5", reply: "預算是30萬，第二期先付10萬5。", style: .concise)
        XCTAssertNotNil(out)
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

    func testLayoutKeyAndSideOffsets() {
        XCTAssertEqual(TypingSurfaces.nextTyping(after: .hant, enabled: [.hant]), .hant)
        XCTAssertEqual(TypingSurfaces.nextTyping(after: .hans, enabled: [.english, .hans]), .english)
        XCTAssertEqual(TypingSurfaces.sideOffsets(count: 3, step: 50), [-50, 0, 50])
        XCTAssertEqual(TypingSurfaces.sideOffsets(count: 2, step: 50), [-25, 25])
        XCTAssertEqual(TypingSurfaces.sideOffsets(count: 1, step: 50), [0])
    }
}
