import XCTest
@testable import UTUVOTypeiOS

/// 鍵盤記憶體防線（`KeyboardMemoryGuard`）與詞表快取清除測試。
final class KeyboardMemoryGuardTests: XCTestCase {
    func testCurrentFootprintBytesIsPositive() {
        XCTAssertGreaterThan(KeyboardMemoryGuard.currentFootprintBytes(), 0)
    }

    func testClassifyAndEvaluateThresholds() {
        let thresholds = KeyboardMemoryGuard.Thresholds.default

        let below = KeyboardMemoryGuard.evaluate(
            footprintBytes: thresholds.elevatedBytes - 1,
            thresholds: thresholds
        )
        XCTAssertEqual(below.snapshot.level, .normal)
        XCTAssertFalse(below.shouldReleaseInactiveIME)
        XCTAssertFalse(below.shouldPurgeCaches)

        let atElevated = KeyboardMemoryGuard.evaluate(
            footprintBytes: thresholds.elevatedBytes,
            thresholds: thresholds
        )
        XCTAssertEqual(atElevated.snapshot.level, .elevated)
        XCTAssertTrue(atElevated.shouldReleaseInactiveIME)
        XCTAssertFalse(atElevated.shouldPurgeCaches)

        let atCritical = KeyboardMemoryGuard.evaluate(
            footprintBytes: thresholds.criticalBytes,
            thresholds: thresholds
        )
        XCTAssertEqual(atCritical.snapshot.level, .critical)
        XCTAssertTrue(atCritical.shouldReleaseInactiveIME)
        XCTAssertTrue(atCritical.shouldPurgeCaches)
    }

    func testRecordPressureEventCapsAtTenAndDoesNotPolluteSmartLog() throws {
        let suiteName = "utuvo.test.memoryguard.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let snapshot = KeyboardMemoryGuard.Snapshot(footprintBytes: 44 * 1024 * 1024, level: .critical)
        for index in 1...12 {
            KeyboardMemoryGuard.recordPressureEvent(
                reason: "burst-\(index)",
                snapshot: snapshot,
                releasedInactiveIME: true,
                purgedCaches: index.isMultiple(of: 2),
                defaults: defaults
            )
        }

        let events = KeyboardMemoryGuard.recentEvents(defaults: defaults)
        XCTAssertEqual(events.count, 10)
        XCTAssertEqual(events.first?["reason"], "burst-3")
        XCTAssertEqual(events.last?["reason"], "burst-12")
        XCTAssertEqual(events.last?["level"], "critical")
        XCTAssertEqual(events.last?["releasedIME"], "1")
        XCTAssertEqual(events.last?["purgedCaches"], "1")
        XCTAssertNotNil(events.last?["mb"])
        XCTAssertNotNil(events.last?["at"])
        XCTAssertNil(defaults.object(forKey: SmartLog.key), "記憶體事件不可寫進 SmartLog.key")
    }

    func testVocabularyPackTermsCacheClearsAndReloadsCleanly() {
        final class CountingSource: PackTermsSource, @unchecked Sendable {
            private let lock = NSLock()
            var readCount = 0
            var clearCount = 0

            func readTermsFile(packID: String) -> [String]? {
                lock.lock(); defer { lock.unlock() }
                readCount += 1
                return ["sample-\(packID)"]
            }

            func clearCache() {
                lock.lock(); defer { lock.unlock() }
                clearCount += 1
            }
        }

        let previous = VocabularyPacks.termsSource
        let counting = CountingSource()
        VocabularyPacks.setTermsSourceForTest(counting)
        defer { VocabularyPacks.setTermsSourceForTest(previous) }

        XCTAssertEqual(VocabularyPacks.termsSource.readTermsFile(packID: "audio"), ["sample-audio"])
        XCTAssertEqual(counting.readCount, 1)
        VocabularyPacks.clearLoadedTermsCache()
        XCTAssertEqual(counting.clearCount, 1)

        // 真實 BundlePackTermsSource 清除快取後仍可重讀同份詞表
        let bundleSource = BundlePackTermsSource(bundle: .main)
        let firstLoad = bundleSource.readTermsFile(packID: "computing")
        XCTAssertNotNil(firstLoad)
        XCTAssertFalse(firstLoad?.isEmpty ?? true)
        bundleSource.clearCache()
        let secondLoad = bundleSource.readTermsFile(packID: "computing")
        XCTAssertEqual(firstLoad, secondLoad)
    }
}

extension KeyboardMemoryGuardTests {
    func testRepeatedPressureCoalescesOnlyLogWrites() {
        var gate = KeyboardMemoryGuard.EventLimiter()
        XCTAssertTrue(gate.shouldRecord(reason: "warning", now: 1))
        for n in 1...8 { XCTAssertFalse(gate.shouldRecord(reason: "warning", now: 1+Double(n)/10)) }
        XCTAssertTrue(gate.shouldRecord(reason: "warning", now: 3))
        XCTAssertTrue(gate.shouldRecord(reason: "hidden", now: 3.1))
    }

    func testTablesReleaseAndReloadWithSameText() {
        let fixer = TraditionalFixer.shared
        let sample = "这一次我想检查文字和标点"
        let expected = fixer.fix(sample)
        XCTAssertNotEqual(expected, sample)
        for _ in 0..<3 {
            XCTAssertTrue(fixer.releaseCachedTables())
            XCTAssertFalse(fixer.releaseCachedTables())
            XCTAssertEqual(fixer.fix(sample),expected)
        }
    }
}
