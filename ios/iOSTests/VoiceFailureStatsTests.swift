import XCTest
@testable import UTUVOTypeiOS
import UTUVOTypeCore

/// 失敗分類的統計（2026-11-20，REA 對標 Typeless 的 `messages__error__audio_service_*` 家族）。
///
/// 這組測試守的是：
///   1. 失敗次數真的會被記下來，而且同一天會累加。
///   2. 跨天彙總時次數加總正確（診斷頁靠這個排序決定先修哪一種）。
///   3. **舊的 usage-daily.json（沒有 failures 欄位）還讀得出來**——讀不出來就代表
///      使用者所有天的用量不見了，那比沒有統計更糟。
final class VoiceFailureStatsTests: XCTestCase {

    private func makeTempDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func calendar(tz: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: tz)!
        c.firstWeekday = 1
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0,
                      tz: String = "Asia/Taipei") -> Date {
        var c = calendar(tz: tz)
        c.timeZone = TimeZone(identifier: tz)!
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    // MARK: - 記失敗

    func testRecordFailureAccumulatesWithinTheDay() {
        let store = DailyUsageStore(directory: makeTempDirectory(), calendar: calendar(tz: "Asia/Taipei"))
        let when = date(2026, 11, 20)
        store.recordFailure(code: "microphoneTaken", at: when)
        store.recordFailure(code: "microphoneTaken", at: when)
        store.recordFailure(code: "noSpeechRecognized", at: when)

        let daily = store.load()
        XCTAssertEqual(daily.count, 1, "同一天應該只有一筆")
        XCTAssertEqual(daily.first?.failureCounts["microphoneTaken"], 2)
        XCTAssertEqual(daily.first?.failureCounts["noSpeechRecognized"], 1)
        XCTAssertEqual(daily.first?.failureTotal, 3)
    }

    /// 沒有 code 不記（空字串不該變成一個無名的失敗種類）。
    func testRecordFailureIgnoresEmptyCode() {
        let store = DailyUsageStore(directory: makeTempDirectory(), calendar: calendar(tz: "Asia/Taipei"))
        store.recordFailure(code: "", at: date(2026, 11, 20))
        XCTAssertTrue(store.load().isEmpty)
    }

    // MARK: - 彙總

    func testSummaryAggregatesFailuresAcrossDays() {
        let daily = [
            DailyUsage(day: "2026-11-19", words: 10, seconds: 5, sessions: 1,
                       failures: ["microphoneTaken": 2]),
            DailyUsage(day: "2026-11-20", words: 20, seconds: 8, sessions: 2,
                       failures: ["microphoneTaken": 1, "noSpeechRecognized": 3]),
        ]
        let summary = UsageCalculator.summary(for: daily)
        XCTAssertEqual(summary.failureCounts["microphoneTaken"], 3)
        XCTAssertEqual(summary.failureCounts["noSpeechRecognized"], 3)
        XCTAssertEqual(summary.totalFailures, 6)
        // 用量數字不受影響。
        XCTAssertEqual(summary.totalWords, 30)
        XCTAssertEqual(summary.sessions, 3)
    }

    // MARK: - 舊檔相容

    /// 舊的 usage-daily.json 沒有 `failures` 欄位 → decode 不能失敗（失敗就代表一整天的用量不見了）。
    func testLegacyUsageFileWithoutFailuresStillDecodes() throws {
        let legacy = """
        [{"day":"2026-11-19","words":42,"seconds":12.5,"sessions":3}]
        """
        let decoded = try JSONDecoder().decode([DailyUsage].self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded.first?.words, 42)
        XCTAssertTrue(decoded.first?.failureCounts.isEmpty ?? false, "沒有資料時應該是空的，不是壞掉")
        XCTAssertEqual(decoded.first?.failureTotal, 0)
    }

    // MARK: - 標籤

    /// 未知代碼要原樣顯示：診斷頁要能看出「有分類我們沒預期到」，不能假裝什麼都沒有。
    func testUnknownFailureCodeIsShownVerbatim() {
        XCTAssertEqual(VoiceFailureLabels.label(for: "someBrandNewCode"), "someBrandNewCode")
    }

    /// 已知代碼給短標籤，而且不該跟代碼一樣（不然等於沒翻譯）。
    func testKnownFailureCodesHaveLabels() {
        for failure in VoiceFailure.allCases {
            let label = VoiceFailureLabels.label(for: failure.code)
            XCTAssertFalse(label.isEmpty, "\(failure.code) 沒有標籤")
            XCTAssertNotEqual(label, failure.code, "\(failure.code) 的標籤沒有翻譯")
        }
    }

    /// 「麥克風被拿走」要使用者先處理別的事；「沒聽見」可以直接再說一次。
    func testNeedsUserActionDistinguishesBlockingFailures() {
        XCTAssertTrue(VoiceFailureLabels.needsUserAction("microphoneTaken"))
        XCTAssertTrue(VoiceFailureLabels.needsUserAction("microphonePermissionDenied"))
        XCTAssertFalse(VoiceFailureLabels.needsUserAction("noSpeechRecognized"))
        XCTAssertFalse(VoiceFailureLabels.needsUserAction("networkUnavailableX"))
    }
}
