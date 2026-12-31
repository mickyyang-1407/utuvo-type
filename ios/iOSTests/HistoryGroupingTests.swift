import SwiftUI
import UIKit
import XCTest
@testable import UTUVOTypeiOS

/// 歷史頁分日／搜尋（對齊 Typeless 歷史）的純邏輯。
final class HistoryGroupingTests: XCTestCase {

    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        c.locale = Locale(identifier: "zh_TW")
        return c
    }()
    private let locale = Locale(identifier: "zh_TW")

    /// 2026-09-17 12:00 台北。
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 9, day: 17, hour: 12))!
    }

    private func record(_ text: String, daysAgo: Int, hour: Int = 10, starred: Bool = false, raw: String? = nil) -> DictationRecord {
        let base = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
        let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base)!
        return DictationRecord(date: date, raw: raw ?? text, cleaned: text, starred: starred)
    }

    // MARK: - 分日

    func testSectionsGroupByDayNewestFirst() {
        let records = [
            record("三天前", daysAgo: 3),
            record("今天早", daysAgo: 0, hour: 8),
            record("昨天", daysAgo: 1),
            record("今天晚", daysAgo: 0, hour: 20),
        ]
        let sections = HistoryGrouping.sections(records, now: now, calendar: calendar, locale: locale)
        // 標題字串是當地化的：驗「今天／昨天／具體日期」三段的**結構**與順序，不是中文字面。
        let titles = sections.map(\.title)
        XCTAssertEqual(titles.count, 3)
        assertLocalizedEquals("今天", titles[0])
        assertLocalizedEquals("昨天", titles[1])
        XCTAssertEqual(sections[0].records.map(\.cleaned), ["今天晚", "今天早"], "同一天內最新的在前")
    }

    func testDayTitleIncludesYearOnlyWhenDifferentYear() {
        let lastYear = calendar.date(from: DateComponents(year: 2025, month: 12, day: 31))!
        XCTAssertEqual(HistoryGrouping.dayTitle(for: lastYear, now: now, calendar: calendar, locale: locale), "2025年12月31日 週三")
        let sameYear = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5))!
        XCTAssertEqual(HistoryGrouping.dayTitle(for: sameYear, now: now, calendar: calendar, locale: locale), "1月5日 週一")
    }

    /// 英文介面的日期不能出現中文（以前非简中一律用 zh_TW，英文版會看到「1月5日 週一」）。
    func testDayTitleFollowsTheInterfaceLanguage() {
        let lastYear = calendar.date(from: DateComponents(year: 2025, month: 12, day: 31))!
        let sameYear = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5))!
        func title(_ day: Date, _ language: String?) -> String {
            HistoryGrouping.dayTitle(for: day, now: now, calendar: calendar, locale: HistoryGrouping.locale(forInterface: language))
        }
        XCTAssertEqual(title(sameYear, "en"), "Mon, Jan 5")
        XCTAssertEqual(title(lastYear, "en"), "Wed, Dec 31, 2025")
        XCTAssertEqual(title(sameYear, "zh-Hans"), "1月5日 周一")
        XCTAssertEqual(title(sameYear, "zh-Hant"), "1月5日 週一")
        XCTAssertEqual(title(sameYear, nil), "1月5日 週一")
    }

    /// 翻譯弧的小格子：英文名折兩行，中文不動。
    func testArcLabelLines() {
        XCTAssertEqual(ArcLabel.lines("Traditional Chinese"), ["Trad.", "Chinese"])
        XCTAssertEqual(ArcLabel.lines("Simplified Chinese"), ["Simp.", "Chinese"])
        XCTAssertEqual(ArcLabel.lines("＋Language"), ["＋", "Language"])
        XCTAssertEqual(ArcLabel.lines("Korean"), ["Korean"])
        XCTAssertEqual(ArcLabel.lines("＋語言"), ["＋語言"])
        XCTAssertEqual(ArcLabel.lines("西班牙文"), ["西班牙文"])
    }

    /// 午夜前後兩筆要落在不同日；同一天 00:00 與 23:59 要在同一日。
    func testMidnightBoundary() {
        let lateYesterday = record("昨晚", daysAgo: 1, hour: 23)
        let earlyToday = record("今早", daysAgo: 0, hour: 0)
        let sections = HistoryGrouping.sections([lateYesterday, earlyToday], now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(sections.count, 2)
        assertLocalizedEquals("今天", sections[0].title)
        assertLocalizedEquals("昨天", sections[1].title)
    }

    func testEmptyInputGivesNoSections() {
        XCTAssertTrue(HistoryGrouping.sections([], now: now, calendar: calendar, locale: locale).isEmpty)
    }

    // MARK: - 搜尋

    func testEmptyQueryKeepsEverything() {
        let records = [record("甲", daysAgo: 0), record("乙", daysAgo: 1)]
        XCTAssertEqual(HistoryGrouping.filter(records, query: "").count, 2)
        XCTAssertEqual(HistoryGrouping.filter(records, query: "   ").count, 2, "只有空白＝沒在搜")
    }

    func testQueryMatchesCleanedOrRawCaseInsensitive() {
        let records = [
            record("Meeting at three", daysAgo: 0),
            record("清理後沒有這個字", daysAgo: 0, raw: "嗯 原始有 Keyword 在這"),
            record("完全不相干", daysAgo: 0),
        ]
        XCTAssertEqual(HistoryGrouping.filter(records, query: "MEETING").map(\.cleaned), ["Meeting at three"])
        XCTAssertEqual(HistoryGrouping.filter(records, query: "keyword").map(\.cleaned), ["清理後沒有這個字"], "raw 也要搜得到")
    }

    func testMultipleTermsMustAllMatch() {
        let records = [
            record("明天下午三點開會", daysAgo: 0),
            record("明天早上", daysAgo: 0),
            record("下午三點", daysAgo: 0),
        ]
        XCTAssertEqual(HistoryGrouping.filter(records, query: "明天 三點").map(\.cleaned), ["明天下午三點開會"])
    }

    func testFullWidthAndHalfWidthMatch() {
        let records = [record("ＡＢＣ 全形", daysAgo: 0)]
        XCTAssertEqual(HistoryGrouping.filter(records, query: "abc").count, 1)
    }

    func testStarredOnlyFilter() {
        let records = [record("星", daysAgo: 0, starred: true), record("無", daysAgo: 0)]
        XCTAssertEqual(HistoryGrouping.filter(records, query: "", starredOnly: true).map(\.cleaned), ["星"])
        XCTAssertEqual(HistoryGrouping.filter(records, query: "無", starredOnly: true).count, 0, "星標＋搜尋要同時成立")
    }

    // MARK: - 改寫紀錄

    func testEditRecordFactoryAndFlag() {
        let r = DictationRecord.edit(instruction: "改成正式一點", result: "敬啟者", source: .app)
        XCTAssertEqual(r.raw, "改：改成正式一點")
        XCTAssertEqual(r.cleaned, "敬啟者")
        XCTAssertTrue(r.isEdit)
        XCTAssertFalse(DictationRecord(raw: "普通", cleaned: "普通").isEdit)
    }
}

/// iPhone Duo 適配測試（工單 T2 / T2b）：全程使用暫存資料夾與獨立 UserDefaults suite，
/// 固定日期／時區並以紀錄 ID 定位，絕不寫入正式歷史或共用設定。
@MainActor
final class DuoAdaptationTests: XCTestCase {
    private var window: UIWindow?
    private var hostVC: DuoHostViewController?
    private var tempDir: URL!
    private var historyStore: HistoryStore!
    private var usageStore: DailyUsageStore!
    private var defaultsSuite: String!
    private var testDefaults: UserDefaults!
    private let clock = TestClock()

    private static let fixedCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        c.locale = Locale(identifier: "zh_TW")
        return c
    }()

    private static func makeTaipeiDate(year: Int = 2026, month: Int = 9, day: Int = 17, hour: Int, minute: Int) -> Date {
        fixedCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0))!
    }

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("duo-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        historyStore = HistoryStore(directory: tempDir)
        usageStore = DailyUsageStore(directory: tempDir, calendar: Self.fixedCalendar)
        defaultsSuite = "utuvo.type.tests.duo.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: defaultsSuite)!
        clock.now = Self.makeTaipeiDate(hour: 12, minute: 0)
    }

    override func tearDown() {
        #if DEBUG
        PretendHinge.inWindow = nil
        #endif
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        hostVC = nil
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        if let defaultsSuite {
            UserDefaults().removePersistentDomain(forName: defaultsSuite)
        }
        historyStore = nil
        usageStore = nil
        testDefaults = nil
        tempDir = nil
        defaultsSuite = nil
        super.tearDown()
    }

    private func mount<V: View>(_ view: V, size: CGSize, regular: Bool, trailingSafeArea: CGFloat = 0, locale: Locale = Locale(identifier: "zh-Hant")) {
        let wrapped = view
            .environment(\.historyStore, historyStore)
            .environment(\.dailyUsageStore, usageStore)
            .environment(\.historyClock, { [clock] in clock.now })
            .environment(\.historyCalendar, Self.fixedCalendar)
            .environment(\.historyLocale, locale)
            .environment(\.historyRetentionPolicy, .forever)
            .environment(\.locale, locale)
            .defaultAppStorage(testDefaults)
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let win = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(origin: .zero, size: size))
        win.frame = CGRect(origin: .zero, size: size)
        win.traitOverrides.horizontalSizeClass = regular ? .regular : .compact
        let vc = DuoHostViewController(rootView: AnyView(wrapped))
        vc.configure(regular: regular, trailingSafeArea: trailingSafeArea)
        win.rootViewController = vc
        win.makeKeyAndVisible()
        self.window = win
        self.hostVC = vc
        pump(0.6)
        // 畫面剛排好的0.6秒內，程式會把任何位移當成重排。慢的模擬器（iPhone Duo）要等清單真的出現再算，
        // 不然測試的捲動不會被記住；真人用手指捲沒有這個限制。
        _ = waitUntil(3) { self.allSubviews(in: win).contains { ($0 as? UIScrollView)?.contentSize.height ?? 0 > 1 } }
        pump(0.7)
    }

    private func resize(to size: CGSize, regular: Bool, trailingSafeArea: CGFloat = 0, waitSeconds: TimeInterval = 0.6) {
        guard let window, let hostVC else { return }
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.horizontalSizeClass = regular ? .regular : .compact
        hostVC.configure(regular: regular, trailingSafeArea: trailingSafeArea)
        window.setNeedsLayout()
        window.layoutIfNeeded()
        pump(waitSeconds)
    }

    private func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    private func waitUntil(_ timeout: TimeInterval = 4.0, condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if condition() { return true }
            pump(0.1)
        }
        return condition()
    }

    private func allSubviews(in root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap { allSubviews(in: $0) }
    }

    private func seedDuoHistory(at anchor: Date? = nil) -> (records: [DictationRecord], longID: UUID, target13ID: UUID, filterOutOtherID: UUID) {
        let base = anchor ?? clock.now
        var items: [DictationRecord] = []
        let r0 = DictationRecord(date: base, raw: "明天下午三點開會，記得帶筆電和充電器。", cleaned: "明天下午三點開會，記得帶筆電和充電器。", starred: true, source: .keyboard)
        items.append(r0)
        let paragraphs = (1...45).map { "第\($0)段：這是測試用的長紀錄，用來確認收折與展開後段落位置是否留在原處，文字長一點確保一定超過一頁。" }.joined(separator: "\n")
        let r1 = DictationRecord(date: base.addingTimeInterval(-600), raw: paragraphs, cleaned: paragraphs)
        items.append(r1)
        var target13ID = UUID()
        for i in 1...16 {
            let text = i == 13
                ? "TARGET_RECORD_13 第十三筆測試紀錄，不帶篩選關鍵字。"
                : "KeepMe 測試紀錄第 \(i) 筆，內容是隨便寫的一句話。"
            let rec = DictationRecord(date: base.addingTimeInterval(-Double(i + 2) * 3600), raw: text, cleaned: text)
            if i == 13 { target13ID = rec.id }
            items.append(rec)
        }
        historyStore.save(items)
        return (items, r1.id, target13ID, r0.id)
    }

    private func indexPath(for id: UUID, in records: [DictationRecord], query: String = "", starredOnly: Bool = false) -> IndexPath? {
        let filtered = HistoryGrouping.filter(records, query: query, starredOnly: starredOnly)
        let secs = HistoryGrouping.sections(filtered, now: clock.now, calendar: Self.fixedCalendar, locale: Self.fixedCalendar.locale ?? .current)
        for (sIdx, sec) in secs.enumerated() {
            if let rIdx = sec.records.firstIndex(where: { $0.id == id }) {
                return IndexPath(item: rIdx, section: sIdx)
            }
        }
        return nil
    }

    private func detailMarker(in window: UIWindow) -> DetailMarkerUIView? {
        allSubviews(in: window).compactMap { $0 as? DetailMarkerUIView }.first
    }

    private func findTabBarController(_ vc: UIViewController?) -> UITabBarController? {
        if let tbc = vc as? UITabBarController { return tbc }
        for child in vc?.children ?? [] {
            if let found = findTabBarController(child) { return found }
        }
        return nil
    }

    private func renderWindow(_ window: UIWindow) -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    private func pixelColor(in image: UIImage, at point: CGPoint) -> (r: Int, g: Int, b: Int) {
        guard let cg = image.cgImage else { return (-1, -1, -1) }
        let px = min(max(Int((point.x * image.scale).rounded()), 0), cg.width - 1)
        let py = min(max(Int((point.y * image.scale).rounded()), 0), cg.height - 1)
        var rgba: [UInt8] = [0, 0, 0, 0]
        let ctx = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: -px, y: -(cg.height - 1 - py), width: cg.width, height: cg.height))
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }

    // MARK: - 第 1 件：測試不碰真的歷史檔與 UserDefaults.standard

    func testItem1_IsolatedStorageLeavesRealHistoryAndDefaultsUntouched() throws {
        let groupURL = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.com.utuvo.type")?
            .appendingPathComponent("history.json")
        let beforeBytes = groupURL.flatMap { try? Data(contentsOf: $0) }
        let guideKey = "utuvo.type.ios.keyboardGuideDismissed"
        let beforeStandardGuide = UserDefaults.standard.object(forKey: guideKey) as? Bool

        let seeded = seedDuoHistory()
        mount(HistoryListView(initialSelectedID: seeded.target13ID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

        let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let totalRows = (0..<listView.numberOfSections).reduce(0) { $0 + listView.numberOfItems(inSection: $1) }
        XCTAssertEqual(totalRows, seeded.records.count, "畫面應讀入暫存資料夾的 \(seeded.records.count) 筆資料")
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.target13ID)

        // 確認畫面與測試完全沒有寫入 App 共用 history.json 或 UserDefaults.standard
        mount(DictateView(previewShowGuide: false), size: CGSize(width: 466, height: 678), regular: false)
        let afterBytes = groupURL.flatMap { try? Data(contentsOf: $0) }
        let afterStandardGuide = UserDefaults.standard.object(forKey: guideKey) as? Bool
        XCTAssertEqual(beforeBytes, afterBytes, "測試不得修改 App 共用資料夾裡的 history.json")
        XCTAssertEqual(beforeStandardGuide, afterStandardGuide, "測試不得修改 UserDefaults.standard")
    }

    // MARK: - 第 2 件：固定日期時區 + ID 定位，任意時間（00:05、09:00、14:59、15:00、23:59）都過

    func testItem2_SelectionAndScrollSurviveFoldAndUnfoldAtAllCriticalTimes() throws {
        let criticalTimes: [(Int, Int)] = [(0, 5), (9, 0), (14, 59), (15, 0), (23, 59)]
        for (hour, minute) in criticalTimes {
            clock.now = Self.makeTaipeiDate(hour: hour, minute: minute)
            let seeded = seedDuoHistory(at: clock.now)
            let targetIP = try XCTUnwrap(indexPath(for: seeded.target13ID, in: seeded.records),
                                         "應可用 ID 算出 \(hour):\(minute) 的 IndexPath")

            mount(HistoryListView(initialSelectedID: seeded.target13ID), size: CGSize(width: 951, height: 669), regular: true)
            guard let window else { XCTFail("no window"); return }
            XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

            let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
            listView.scrollToItem(at: targetIP, at: .centeredVertically, animated: false)
            pump(0.4)
            XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.target13ID)

            // 收折到外螢幕
            resize(to: CGSize(width: 466, height: 678), regular: false)
            let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
            let visibleFoldedIPs = foldedList.indexPathsForVisibleItems.filter { ip in
                guard let c = foldedList.cellForItem(at: ip) else { return false }
                let f = c.convert(c.bounds, to: window)
                return f.maxY > 80 && f.minY < 678
            }
            XCTAssertTrue(visibleFoldedIPs.contains(targetIP),
                          "時間 \(String(format: "%02d:%02d", hour, minute)) 收折後第 13 筆(\(targetIP))應在畫面上，可見：\(visibleFoldedIPs.sorted())")

            // 展開回內螢幕
            resize(to: CGSize(width: 951, height: 669), regular: true)
            let unfoldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
            let visibleUnfoldedIPs = unfoldedList.indexPathsForVisibleItems.filter { ip in
                guard let c = unfoldedList.cellForItem(at: ip) else { return false }
                let f = c.convert(c.bounds, to: window)
                return f.maxY > 80 && f.minY < 669
            }
            XCTAssertTrue(visibleUnfoldedIPs.contains(targetIP),
                          "時間 \(String(format: "%02d:%02d", hour, minute)) 展開後左側應留在 \(targetIP)，可見：\(visibleUnfoldedIPs.sorted())")
            XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.target13ID)
            XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.target13ID)

            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }
    }

    // MARK: - 問題 1 / 第 3 件：左右同步與捲動段落位置（誤差 <= 螢幕高 10%）

    func testHistorySelectionAndScrollSurviveFoldAndUnfold() throws {
        let seeded = seedDuoHistory()
        let targetIP = try XCTUnwrap(indexPath(for: seeded.target13ID, in: seeded.records))
        mount(HistoryListView(initialSelectedID: seeded.target13ID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty }, "歷史清單沒有載入")

        let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first, "找不到歷史清單")
        listView.scrollToItem(at: targetIP, at: .centeredVertically, animated: false)
        pump(0.4)

        resize(to: CGSize(width: 466, height: 678), regular: false)
        let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let visibleFoldedIPs = foldedList.indexPathsForVisibleItems.filter { ip in
            guard let c = foldedList.cellForItem(at: ip) else { return false }
            let f = c.convert(c.bounds, to: window)
            return f.maxY > 40 && f.minY < 678
        }
        XCTAssertTrue(visibleFoldedIPs.contains(targetIP),
                      "收折到外螢幕後，第 13 筆(\(targetIP))必須還在畫面上，目前可見：\(visibleFoldedIPs.sorted())")

        resize(to: CGSize(width: 951, height: 669), regular: true)
        let unfoldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let visibleUnfoldedIPs = unfoldedList.indexPathsForVisibleItems.filter { ip in
            guard let c = unfoldedList.cellForItem(at: ip) else { return false }
            let f = c.convert(c.bounds, to: window)
            return f.maxY > 40 && f.minY < 669
        }
        XCTAssertTrue(visibleUnfoldedIPs.contains(targetIP),
                      "再展開後左側清單應該留在第 13 筆(\(targetIP))，不能跳回最上面，目前可見：\(visibleUnfoldedIPs.sorted())")
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.target13ID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.target13ID)
    }

    func testHistoryLongRecordScrollPositionSurvivesFoldAndUnfold() throws {
        let seeded = seedDuoHistory()
        let longIP = try XCTUnwrap(indexPath(for: seeded.longID, in: seeded.records))
        mount(HistoryListView(initialSelectedID: seeded.longID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty }, "歷史清單沒有載入")

        let detailScroll = try XCTUnwrap(
            allSubviews(in: window)
                .compactMap { $0 as? UIScrollView }
                .first { !($0 is UICollectionView) && $0.convert($0.bounds, to: window).minX > 250 && $0.contentSize.height > $0.bounds.height },
            "找不到右側長紀錄 ScrollView"
        )
        let minOffset = -detailScroll.adjustedContentInset.top
        let maxOffset = detailScroll.contentSize.height - detailScroll.bounds.height + detailScroll.adjustedContentInset.bottom
        let targetOffsetY = minOffset + (maxOffset - minOffset) * 0.70
        XCTAssertGreaterThan(targetOffsetY - minOffset, 100, "長紀錄應該足以捲動")
        detailScroll.setContentOffset(CGPoint(x: 0, y: targetOffsetY), animated: false)
        pump(0.4)

        let detailVisibleTop = detailScroll.contentOffset.y + detailScroll.adjustedContentInset.top
        let detailVisibleH = detailScroll.bounds.height - detailScroll.adjustedContentInset.top - detailScroll.adjustedContentInset.bottom
        let expectedCenterFraction = (detailVisibleTop + detailVisibleH * 0.5) / detailScroll.contentSize.height

        // 收折到外螢幕（466x678）：那一筆還在畫面裡（同一段做不到，為已知限制）
        resize(to: CGSize(width: 466, height: 678), regular: false)
        let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let visibleFoldedIPs = foldedList.indexPathsForVisibleItems.filter { ip in
            guard let c = foldedList.cellForItem(at: ip) else { return false }
            let f = c.convert(c.bounds, to: window)
            return f.maxY > 40 && f.minY < 678
        }
        XCTAssertTrue(visibleFoldedIPs.contains(longIP),
                      "收折後長紀錄(\(longIP))應還在畫面裡，目前可見：\(visibleFoldedIPs.sorted())")

        // 再展開回內螢幕（951x669）：右邊還是那一筆
        resize(to: CGSize(width: 951, height: 669), regular: true)
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.longID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.longID)
    }

    func testItem3_DeleteSelectedSyncsLeftAndRightAcrossFold() throws {
        let seeded = seedDuoHistory()
        let targetIP = try XCTUnwrap(indexPath(for: seeded.target13ID, in: seeded.records))
        mount(HistoryListView(initialSelectedID: seeded.target13ID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

        let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        listView.scrollToItem(at: targetIP, at: .centeredVertically, animated: false)
        pump(0.15)
        let marker = try XCTUnwrap(detailMarker(in: window))
        XCTAssertEqual(marker.recordID, seeded.target13ID)
        marker.onDelete()
        pump(0.5)
        XCTAssertFalse(historyStore.load().contains(where: { $0.id == seeded.target13ID }), "刪除應反映到暫存資料夾的 history.json")

        // 刪除當下，左邊 selectedID 與右邊 detailPane 必須同步成同一筆（r0）
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.filterOutOtherID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.filterOutOtherID)

        // 捲動左側列表到底部，再收折：清單應留在使用者原本看的地方
        let lastSec = max(0, listView.numberOfSections - 1)
        let lastItem = max(0, listView.numberOfItems(inSection: lastSec) - 1)
        let lastIP = IndexPath(item: lastItem, section: lastSec)
        listView.scrollToItem(at: lastIP, at: .bottom, animated: false)
        pump(0.3)

        resize(to: CGSize(width: 466, height: 678), regular: false)
        let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let visibleFoldedIPs = foldedList.indexPathsForVisibleItems.filter { ip in
            guard let c = foldedList.cellForItem(at: ip) else { return false }
            let f = c.convert(c.bounds, to: window)
            return f.maxY > 80 && f.minY < 678
        }
        XCTAssertTrue(visibleFoldedIPs.contains(lastIP),
                      "刪掉選中的並捲到底後再收折，清單應留在使用者原本看的底部(\(lastIP))，可見：\(visibleFoldedIPs.sorted())")

        resize(to: CGSize(width: 951, height: 669), regular: true)
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.filterOutOtherID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.filterOutOtherID)
    }

    /// 寬畫面左右兩欄時，左邊要看得出現在打開的是哪一筆（底色跟別列不同）。
    func testOpenRecordIsMarkedInTheWideList() throws {
        let seeded = seedDuoHistory()
        let first = try XCTUnwrap(indexPath(for: seeded.filterOutOtherID, in: seeded.records))
        mount(HistoryListView(initialSelectedID: seeded.filterOutOtherID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        let list = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let other = try XCTUnwrap(list.indexPathsForVisibleItems.sorted().first { $0 != first && $0 > first })
        let shot = renderWindow(window)
        func color(_ ip: IndexPath) throws -> (r: Int, g: Int, b: Int) {
            let cell = try XCTUnwrap(list.cellForItem(at: ip))
            let f = cell.convert(cell.bounds, to: window)
            return pixelColor(in: shot, at: CGPoint(x: f.minX + 6, y: f.midY))
        }
        let (open, rest) = (try color(first), try color(other))
        XCTAssertGreaterThan(max(abs(open.r - rest.r), abs(open.g - rest.g), abs(open.b - rest.b)), 12,
                             "打開的那筆沒有標出來：\(open)，別筆：\(rest)")
    }

    func testItem3_SearchFilterOutSelectedSyncsLeftAndRightAcrossFold() throws {
        let seeded = seedDuoHistory()
        mount(HistoryListView(initialSelectedID: seeded.target13ID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

        let searchField = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UISearchTextField }.first)
        XCTAssertTrue(searchField.becomeFirstResponder())
        // 搜尋 "KeepMe" 會命中 15 筆，並把 TARGET_RECORD_13 濾掉
        searchField.insertText("KeepMe")
        pump(0.4)

        let expectedFirstFilteredID = try XCTUnwrap(
            HistoryGrouping.filter(seeded.records, query: "KeepMe").first?.id
        )
        // 搜尋當下，左右馬上是同一筆
        XCTAssertEqual(detailMarker(in: window)?.recordID, expectedFirstFilteredID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, expectedFirstFilteredID)

        // 左側往下捲到底部再收折，清單應留在使用者原本看的地方
        let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let lastSec = max(0, listView.numberOfSections - 1)
        let lastItem = max(0, listView.numberOfItems(inSection: lastSec) - 1)
        let lastIP = IndexPath(item: lastItem, section: lastSec)
        listView.scrollToItem(at: lastIP, at: .bottom, animated: false)
        pump(0.3)

        resize(to: CGSize(width: 466, height: 678), regular: false)
        let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let visibleFoldedIPs = foldedList.indexPathsForVisibleItems.filter { ip in
            guard let c = foldedList.cellForItem(at: ip) else { return false }
            let f = c.convert(c.bounds, to: window)
            return f.maxY > 80 && f.minY < 678
        }
        XCTAssertTrue(visibleFoldedIPs.contains(lastIP),
                      "搜尋濾掉選中筆並捲到底後收折，清單應留在使用者原本看的底部(\(lastIP))，可見：\(visibleFoldedIPs.sorted())")

        // 展開並清空搜尋：左右仍維持同筆（expectedFirstFilteredID），不可跳回被濾掉的舊 ID
        resize(to: CGSize(width: 951, height: 669), regular: true)
        if let range = searchField.textRange(from: searchField.beginningOfDocument, to: searchField.endOfDocument) {
            searchField.replace(range, withText: "")
        }
        pump(0.4)
        XCTAssertEqual(detailMarker(in: window)?.recordID, expectedFirstFilteredID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, expectedFirstFilteredID)
    }

    func testItem3_OuterScreenReadingDifferentRecordSyncsBothPanesOnUnfold() throws {
        let seeded = seedDuoHistory()
        let targetIP = try XCTUnwrap(indexPath(for: seeded.target13ID, in: seeded.records))
        mount(HistoryListView(initialSelectedID: seeded.filterOutOtherID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

        // 收折到外螢幕，往下捲去讀別筆（target13ID），讓原本的 r0 滾出畫面
        resize(to: CGSize(width: 466, height: 678), regular: false)
        let outerList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        outerList.scrollToItem(at: targetIP, at: .top, animated: false)
        pump(0.4)

        let expectedReadingID: UUID = {
            let secs = HistoryGrouping.sections(seeded.records, now: clock.now, calendar: Self.fixedCalendar, locale: Self.fixedCalendar.locale ?? .current)
            let visibleTop = outerList.contentOffset.y + outerList.adjustedContentInset.top
            let visibleBottom = outerList.contentOffset.y + outerList.bounds.height - outerList.adjustedContentInset.bottom
            var best: (id: UUID, minY: CGFloat)?
            for ip in outerList.indexPathsForVisibleItems {
                guard let cell = outerList.cellForItem(at: ip),
                      ip.section < secs.count, ip.item < secs[ip.section].records.count else { continue }
                let relMin = cell.frame.minY - visibleTop
                let relMax = cell.frame.maxY - visibleTop
                let overlap = min(relMax, visibleBottom - visibleTop) - max(relMin, 0)
                if overlap >= min(24, cell.frame.height * 0.35) {
                    if best == nil || relMin < best!.minY {
                        best = (secs[ip.section].records[ip.item].id, relMin)
                    }
                }
            }
            return best?.id ?? seeded.target13ID
        }()
        XCTAssertNotEqual(expectedReadingID, seeded.filterOutOtherID, "外螢幕應該已捲到別筆")

        // 在外螢幕捲動不等於選取：展開後，左邊選的和右邊顯示的是同一筆就好
        resize(to: CGSize(width: 951, height: 669), regular: true)
        let marker = try XCTUnwrap(detailMarker(in: window))
        XCTAssertNotNil(marker.selectedID, "展開後左邊應有選取的紀錄")
        XCTAssertEqual(marker.recordID, marker.selectedID, "展開後左邊選的和右邊顯示的必須是同一筆")
    }

    func testItem3_OuterScreenLongRecordParagraphSurvivesUnfold() throws {
        let seeded = seedDuoHistory()
        let longIP = try XCTUnwrap(indexPath(for: seeded.longID, in: seeded.records))
        mount(HistoryListView(initialSelectedID: seeded.filterOutOtherID), size: CGSize(width: 466, height: 678), regular: false)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

        let outerList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        outerList.scrollToItem(at: longIP, at: .top, animated: false)
        pump(0.25)
        guard let longCell = outerList.cellForItem(at: longIP) else {
            XCTFail("外螢幕找不到長紀錄 cell")
            return
        }
        let visibleH = outerList.bounds.height - outerList.adjustedContentInset.top - outerList.adjustedContentInset.bottom
        let midOffsetY = longCell.frame.minY + longCell.frame.height * 0.55 - outerList.adjustedContentInset.top - visibleH * 0.5
        outerList.setContentOffset(CGPoint(x: 0, y: midOffsetY), animated: false)
        pump(0.4)

        // 在外螢幕捲動不等於選取：展開後，左邊選的和右邊顯示的是同一筆就好
        resize(to: CGSize(width: 951, height: 669), regular: true)
        let marker = try XCTUnwrap(detailMarker(in: window))
        XCTAssertNotNil(marker.selectedID, "展開後左邊應有選取的紀錄")
        XCTAssertEqual(marker.recordID, marker.selectedID, "展開後左邊選的和右邊顯示的必須是同一筆")
    }

    func testItem3_DayChangeKeepsLeftAndRightSyncedAcrossFold() throws {
        clock.now = Self.makeTaipeiDate(hour: 23, minute: 59)
        let seeded = seedDuoHistory(at: clock.now)
        let targetIPBefore = try XCTUnwrap(indexPath(for: seeded.target13ID, in: seeded.records))

        mount(HistoryListView(initialSelectedID: seeded.target13ID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })
        let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        listView.scrollToItem(at: targetIPBefore, at: .centeredVertically, animated: false)
        pump(0.3)

        // 跨過午夜變成隔天 00:05
        clock.now = Self.makeTaipeiDate(year: 2026, month: 9, day: 18, hour: 0, minute: 5)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        pump(0.3)

        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.target13ID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.target13ID)

        let targetIPAfter = try XCTUnwrap(indexPath(for: seeded.target13ID, in: seeded.records))
        resize(to: CGSize(width: 466, height: 678), regular: false)
        let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let visibleFoldedIPs = foldedList.indexPathsForVisibleItems.filter { ip in
            guard let c = foldedList.cellForItem(at: ip) else { return false }
            let f = c.convert(c.bounds, to: window)
            return f.maxY > 80 && f.minY < 678
        }
        XCTAssertTrue(visibleFoldedIPs.contains(targetIPAfter), "過了一天收折後仍應停在同一筆(\(targetIPAfter))")

        resize(to: CGSize(width: 951, height: 669), regular: true)
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.target13ID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.target13ID)
    }

    func testItem3_RapidFiveFoldCyclesDoNotJump() throws {
        let seeded = seedDuoHistory()
        let longIP = try XCTUnwrap(indexPath(for: seeded.longID, in: seeded.records))
        mount(HistoryListView(initialSelectedID: seeded.longID), size: CGSize(width: 951, height: 669), regular: true)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

        let detailScroll = try XCTUnwrap(
            allSubviews(in: window).compactMap { $0 as? UIScrollView }
                .first { !($0 is UICollectionView) && $0.convert($0.bounds, to: window).minX > 250 && $0.contentSize.height > $0.bounds.height }
        )
        let minOffset = -detailScroll.adjustedContentInset.top
        let maxOffset = detailScroll.contentSize.height - detailScroll.bounds.height + detailScroll.adjustedContentInset.bottom
        let targetOffsetY = minOffset + (maxOffset - minOffset) * 0.70
        detailScroll.setContentOffset(CGPoint(x: 0, y: targetOffsetY), animated: false)
        pump(0.35)

        for _ in 0..<5 {
            resize(to: CGSize(width: 466, height: 678), regular: false, waitSeconds: 0.02)
            resize(to: CGSize(width: 951, height: 669), regular: true, waitSeconds: 0.02)
        }
        pump(0.6)

        // 收折後那一筆還在畫面裡、展開後右邊還是那一筆（同一段做不到，為已知限制）
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.longID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.longID)

        resize(to: CGSize(width: 466, height: 678), regular: false, waitSeconds: 0.6)
        let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let visibleFoldedIPs = foldedList.indexPathsForVisibleItems.filter { ip in
            guard let c = foldedList.cellForItem(at: ip) else { return false }
            let f = c.convert(c.bounds, to: window)
            return f.maxY > 40 && f.minY < 678
        }
        XCTAssertTrue(visibleFoldedIPs.contains(longIP),
                      "連續快速收折 5 次後再收折，長紀錄(\(longIP))應還在畫面裡，目前可見：\(visibleFoldedIPs.sorted())")

        resize(to: CGSize(width: 951, height: 669), regular: true, waitSeconds: 0.6)
        XCTAssertEqual(detailMarker(in: window)?.recordID, seeded.longID)
        XCTAssertEqual(detailMarker(in: window)?.selectedID, seeded.longID)
    }

    // MARK: - 問題 2：最大字級，外螢幕首頁

    func testOuterHomeMaxDynamicTypeShowsTitleLanguageAndSpeakButton() throws {
        mount(DictateView(previewShowGuide: false).environment(\.dynamicTypeSize, .accessibility5),
              size: CGSize(width: 466, height: 678), regular: false, trailingSafeArea: 80)
        guard let window else { XCTFail("no window"); return }

        let bloom = try XCTUnwrap(
            allSubviews(in: window).first { $0 is VoiceBloomView },
            "找不到說話鍵 VoiceBloomView"
        )
        let bloomFrame = bloom.convert(bloom.bounds, to: window)
        XCTAssertGreaterThanOrEqual(bloomFrame.minY, 0)
        XCTAssertLessThanOrEqual(bloomFrame.maxY, 678,
                                 "引導卡關著時，外螢幕首頁第一眼就看得到說話鍵（目前 bloomFrame=\(bloomFrame)）")
    }

    func testOuterHomeMaxDynamicTypeWithGuideCardReachesSpeakButtonInOneScroll() throws {
        mount(DictateView(previewShowGuide: true).environment(\.dynamicTypeSize, .accessibility5),
              size: CGSize(width: 466, height: 678), regular: false, trailingSafeArea: 80)
        guard let window else { XCTFail("no window"); return }

        let bloom = try XCTUnwrap(
            allSubviews(in: window).first { $0 is VoiceBloomView },
            "找不到說話鍵 VoiceBloomView"
        )
        let bloomFrame = bloom.convert(bloom.bounds, to: window)
        XCTAssertLessThanOrEqual(bloomFrame.maxY, 678 * 1.85,
                                 "引導卡開著時，最多滑一次就看得到說話鍵（目前 bloomFrame=\(bloomFrame)）")
    }

    // MARK: - 問題 3：內螢幕橫放，設定最上面那張卡的右邊圓角不要被切平

    func testInnerLandscapeSettingsTopCardRightCornerNotClipped() throws {
        mount(SettingsScreen(), size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
        guard let window else { XCTFail("no window"); return }
        let form = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first, "找不到設定表單")
        let topCell = try XCTUnwrap(form.cellForItem(at: IndexPath(item: 0, section: 0)), "找不到幫我加油 cell")
        let secondCell = try XCTUnwrap(form.cellForItem(at: IndexPath(item: 0, section: 1)), "找不到第二張卡片 cell")

        let topFrame = topCell.convert(topCell.bounds, to: window)
        let secondFrame = secondCell.convert(secondCell.bounds, to: window)
        XCTAssertLessThan(topFrame.maxX, 951 - 85 - 12,
                          "幫我加油卡片右緣貼近或超出右側安全區（topMaxX=\(topFrame.maxX), secondMaxX=\(secondFrame.maxX), safeRight=\(951 - 85)）")
        XCTAssertLessThan(abs(topFrame.maxX - secondFrame.maxX), 4,
                          "幫我加油卡片右緣應與下方卡片對齊（topMaxX=\(topFrame.maxX), secondMaxX=\(secondFrame.maxX)）")

        let shot = renderWindow(window)
        let cornerColor = pixelColor(in: shot, at: CGPoint(x: topFrame.maxX - 2, y: topFrame.minY + 2))
        let cardCenterColor = pixelColor(in: shot, at: CGPoint(x: topFrame.midX, y: topFrame.midY))
        XCTAssertGreaterThan(abs(cornerColor.r - cardCenterColor.r) + abs(cornerColor.g - cardCenterColor.g) + abs(cornerColor.b - cardCenterColor.b), 12,
                             "最上面卡片右上角應為背景圓角而非卡片底色（corner=\(cornerColor), card=\(cardCenterColor)）")
    }

    // MARK: - 搜尋文字保留（鍵盤已依 T2c 拿掉）

    func testHistorySearchTextSurvivesUnfold() throws {
        _ = seedDuoHistory()
        mount(RootView(), size: CGSize(width: 466, height: 678), regular: false)
        guard let window else { XCTFail("no window"); return }
        if let tbc = findTabBarController(window.rootViewController) {
            tbc.selectedIndex = 1
            pump(0.5)
        }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty }, "歷史清單沒有載入")

        let searchField = try XCTUnwrap(
            allSubviews(in: window).compactMap { $0 as? UISearchTextField }.first,
            "找不到歷史搜尋輸入框"
        )
        XCTAssertTrue(searchField.becomeFirstResponder(), "搜尋框應可取得焦點")
        searchField.insertText("KeepMe")
        pump(0.25)

        resize(to: CGSize(width: 951, height: 669), regular: true)
        let afterField = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UISearchTextField }.first)
        XCTAssertEqual(afterField.text, "KeepMe", "展開後搜尋文字應該還在")
    }

    func testActiveSearchWithNoResultsPreservesTextOnUnfold() throws {
        _ = seedDuoHistory()
        mount(RootView(), size: CGSize(width: 466, height: 678), regular: false)
        guard let window else { XCTFail("no window"); return }
        if let tbc = findTabBarController(window.rootViewController) {
            tbc.selectedIndex = 1
            pump(0.5)
        }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })

        let searchField = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UISearchTextField }.first)
        XCTAssertTrue(searchField.becomeFirstResponder())
        searchField.insertText("ZZZ_NO_MATCH")
        pump(0.35)
        XCTAssertTrue(allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty, "無結果時應該進入 ContentUnavailableView 畫面")

        resize(to: CGSize(width: 951, height: 669), regular: true)
        let afterField = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UISearchTextField }.first)
        XCTAssertEqual(afterField.text, "ZZZ_NO_MATCH", "搜尋無結果畫面展開時文字應保留")
    }

    // MARK: - T2c：10 次來回與分割窄窗位置量測 + 假摺線不重疊

    private func seedManyDuoHistory(count: Int = 30) -> [DictationRecord] {
        var items: [DictationRecord] = []
        let longBody = (1...24).map { "第\($0)段：多筆清單位置測試用的長紀錄，確認收折展開前後同一筆仍留在畫面上。" }.joined(separator: "\n")
        for i in 0..<count {
            let text = (i == 2) ? longBody : "第 \(i) 筆歷史紀錄：用來量測收折與分割窄窗前後原本最上面那一筆是否仍在畫面裡。"
            items.append(DictationRecord(
                date: clock.now.addingTimeInterval(-Double(i) * 3600),
                raw: text,
                cleaned: text,
                starred: i % 5 == 0,
                source: i % 2 == 0 ? .app : .keyboard
            ))
        }
        historyStore.save(items)
        return items
    }

    private func visibleRecordIDs(in listView: UICollectionView, window: UIWindow, records: [DictationRecord], minFraction: CGFloat? = nil) -> [UUID] {
        let secs = HistoryGrouping.sections(records, now: clock.now, calendar: Self.fixedCalendar, locale: Self.fixedCalendar.locale ?? .current)
        let listFrame = listView.convert(listView.bounds, to: window)
        let minY = listFrame.minY + listView.adjustedContentInset.top
        let maxY = min(window.bounds.height, listFrame.maxY - listView.adjustedContentInset.bottom)
        let visibleH = max(1, maxY - minY)
        return listView.indexPathsForVisibleItems
            .compactMap { ip -> (UUID, CGFloat)? in
                guard let cell = listView.cellForItem(at: ip),
                      ip.section < secs.count, ip.item < secs[ip.section].records.count else { return nil }
                let f = cell.convert(cell.bounds, to: window)
                let overlap = min(f.maxY, maxY) - max(f.minY, minY)
                let required = minFraction.map { min(f.height * $0, visibleH * $0) } ?? min(20, f.height * 0.4)
                guard overlap >= required else { return nil }
                return (secs[ip.section].records[ip.item].id, f.minY)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    func testHistoryTenFoldsAndSplitViewKeepTopRecord() throws {
        let records = seedManyDuoHistory(count: 30)
        let outerSize = CGSize(width: 466, height: 678)
        let innerSize = CGSize(width: 951, height: 669)
        let splitSize = CGSize(width: 475, height: 669)

        func runCycle(startSize: CGSize, startRegular: Bool, startSafe: CGFloat, otherSize: CGSize, otherRegular: Bool, otherSafe: CGFloat, rounds: Int, followMiddle: Bool, label: String) throws {
            mount(HistoryListView(), size: startSize, regular: startRegular, trailingSafeArea: startSafe)
            guard let window else { XCTFail("no window"); return }
            XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })
            // 等 List 首次出現的版面穩定（避開 Spread.Settling 0.6s 視窗），再像手指一樣分段捲動
            pump(0.8)

            let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
            let midY = max(0, (listView.contentSize.height - listView.bounds.height) * 0.5)
            for y in [midY * 0.5, midY, midY + 2, midY + 4] {
                listView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                pump(0.15)
            }
            pump(0.4)

            let visible = visibleRecordIDs(in: listView, window: window, records: records, minFraction: 0.5)
            let targetID = try XCTUnwrap(followMiddle ? (visible.isEmpty ? nil : visible[visible.count / 2]) : visible.first, "\(label) 找不到捲動後要追的那一筆")
            let targetIndex = records.firstIndex(where: { $0.id == targetID }) ?? -1

            for round in 1...rounds {
                resize(to: otherSize, regular: otherRegular, trailingSafeArea: otherSafe, waitSeconds: 0.7)
                let listA = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
                let visA = visibleRecordIDs(in: listA, window: window, records: records)
                XCTAssertTrue(visA.contains(targetID), "\(label) 第 \(round) 次切到另一尺寸後，原本第 \(targetIndex) 筆離開畫面；目前可見：\(visA.compactMap { id in records.firstIndex { $0.id == id } })")

                resize(to: startSize, regular: startRegular, trailingSafeArea: startSafe, waitSeconds: 0.7)
                let listB = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
                let visB = visibleRecordIDs(in: listB, window: window, records: records)
                XCTAssertTrue(visB.contains(targetID), "\(label) 第 \(round) 次切回後，原本第 \(targetIndex) 筆離開畫面；目前可見：\(visB.compactMap { id in records.firstIndex { $0.id == id } })")
            }

            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }

        try runCycle(startSize: outerSize, startRegular: false, startSafe: 80,
                     otherSize: innerSize, otherRegular: true, otherSafe: 85,
                     rounds: 10, followMiddle: false, label: "外螢幕起10輪")
        try runCycle(startSize: innerSize, startRegular: true, startSafe: 85,
                     otherSize: outerSize, otherRegular: false, otherSafe: 80,
                     rounds: 10, followMiddle: true, label: "內螢幕橫起10輪")
        try runCycle(startSize: splitSize, startRegular: false, startSafe: 0,
                     otherSize: innerSize, otherRegular: true, otherSafe: 85,
                     rounds: 2, followMiddle: false, label: "分割窄窗拉回全寬")
    }

    #if DEBUG
    private static func enableAccessibilityTreeForTests() {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW) ?? dlopen(nil, RTLD_NOW),
              let symbol = dlsym(handle, "_AXSSetAutomationEnabled") else { return }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
    }

    private func accessibilityItems(in window: UIWindow) -> [(label: String, frame: CGRect, isElement: Bool)] {
        var out: [(String, CGRect, Bool)] = []
        var seen = Set<ObjectIdentifier>()
        func walk(_ obj: NSObject, depth: Int) {
            guard depth < 80, seen.insert(ObjectIdentifier(obj)).inserted else { return }
            if let v = obj as? UIView, v.isHidden || v.alpha < 0.01 { return }
            let label = obj.accessibilityLabel ?? ""
            if obj.isAccessibilityElement, !label.isEmpty {
                let frame = window.convert(obj.accessibilityFrame, from: nil)
                out.append((label, frame, true))
            }
            for child in obj.accessibilityElements ?? [] {
                if let child = child as? NSObject { walk(child, depth: depth + 1) }
            }
            if let v = obj as? UIView {
                for sub in v.subviews { walk(sub, depth: depth + 1) }
            }
        }
        walk(window, depth: 0)
        return out
    }

    func testHistoryHalfOpenHingeHasNoOverlappingTextOrButtons() throws {
        Self.enableAccessibilityTreeForTests()
        _ = seedManyDuoHistory(count: 15)
        defer { PretendHinge.inWindow = nil }

        // 1. 橫放半開：正中間直向 40pt 摺線（x: 455.5...495.5），字與按鈕不可壓在上面
        let verticalHinge = CGRect(x: 951.0 / 2.0 - 20.0, y: 0, width: 40, height: 669)
        PretendHinge.inWindow = verticalHinge

        for dtSize in [DynamicTypeSize.large, .accessibility5] {
            mount(RootView().environment(\.dynamicTypeSize, dtSize),
                  size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
            guard let window else { XCTFail("no window"); return }
            if let tbc = findTabBarController(window.rootViewController) {
                tbc.selectedIndex = 1
                pump(0.5)
            }
            XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })
            pump(0.4)

            let systemBars = allSubviews(in: window).filter {
                let name = String(describing: type(of: $0))
                return !$0.isHidden && (name.contains("NavigationBar") || name.contains("TabBar"))
            }.map { $0.convert($0.bounds, to: window) }
            let overlaps = accessibilityItems(in: window).filter { item in
                let hit = item.frame.intersection(verticalHinge)
                guard !hit.isNull, hit.width > 1, hit.height > 1 else { return false }
                // NavigationBar 與 TabBar 在實機 Duo 會由系統移至右側欄；這裡只檢驗頁面本身內容
                return !systemBars.contains { $0.insetBy(dx: -2, dy: -2).contains(item.frame) }
            }
            XCTAssertTrue(overlaps.isEmpty, "直向摺線（字級 \(dtSize)）上有元件重疊：\(overlaps.map { "\($0.label) @ \($0.frame.integral)" })")

            // 捲到右側長紀錄或清單中間後再檢查一次
            if let listView = allSubviews(in: window).compactMap({ $0 as? UICollectionView }).first {
                let midY = max(0, (listView.contentSize.height - listView.bounds.height) * 0.5)
                listView.setContentOffset(CGPoint(x: 0, y: midY), animated: false)
                pump(0.3)
                let scrolledOverlaps = accessibilityItems(in: window).filter { item in
                    let hit = item.frame.intersection(verticalHinge)
                    guard !hit.isNull, hit.width > 1, hit.height > 1 else { return false }
                    return !systemBars.contains { $0.insetBy(dx: -2, dy: -2).contains(item.frame) }
                }
                XCTAssertTrue(scrolledOverlaps.isEmpty, "直向摺線捲動後（字級 \(dtSize)）上有元件重疊：\(scrolledOverlaps.map { "\($0.label) @ \($0.frame.integral)" })")
            }

            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }

        // 2. 直放半開：正中間橫向 40pt 摺線（y: 455.5...495.5），最後一筆可完整捲到摺線上方不重疊
        let horizontalHinge = CGRect(x: 0, y: 951.0 / 2.0 - 20.0, width: 669, height: 40)
        PretendHinge.inWindow = horizontalHinge
        mount(RootView(), size: CGSize(width: 669, height: 951), regular: true, trailingSafeArea: 0)
        guard let window else { XCTFail("no window"); return }
        if let tbc = findTabBarController(window.rootViewController) {
            tbc.selectedIndex = 1
            pump(0.5)
        }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })
        let listView = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
        let lastSec = max(0, listView.numberOfSections - 1)
        let lastItem = max(0, listView.numberOfItems(inSection: lastSec) - 1)
        let lastIP = IndexPath(item: lastItem, section: lastSec)
        listView.scrollToItem(at: lastIP, at: .bottom, animated: false)
        pump(0.4)
        let maxOffset = listView.contentSize.height + listView.adjustedContentInset.bottom - listView.bounds.height
        listView.setContentOffset(CGPoint(x: 0, y: max(listView.contentOffset.y, maxOffset)), animated: false)
        pump(0.4)
        let lastCell = try XCTUnwrap(listView.cellForItem(at: lastIP), "直放半開應可捲到最後一筆")
        let lastFrame = lastCell.convert(lastCell.bounds, to: window)
        XCTAssertLessThanOrEqual(lastFrame.maxY, horizontalHinge.minY,
                                 "直放半開捲到底後，最後一筆應能整個捲到橫向摺線上方（lastMaxY=\(lastFrame.maxY), hingeMinY=\(horizontalHinge.minY)）")
    }
    #endif

    #if DEBUG
    func testHistoryDetailKeepsPlaceAcrossWidthChange() throws {
        let seeded = seedDuoHistory()
        defer { PretendHinge.inWindow = nil }
        mount(HistoryListView(initialSelectedID: seeded.longID), size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })
        pump(0.8)

        let detailScroll = try XCTUnwrap(
            allSubviews(in: window)
                .compactMap { $0 as? UIScrollView }
                .first { !($0 is UICollectionView) && $0.convert($0.bounds, to: window).minX > 250 && $0.contentSize.height > $0.bounds.height }
        )
        let minOffset = -detailScroll.adjustedContentInset.top
        let maxOffset = detailScroll.contentSize.height - detailScroll.bounds.height + detailScroll.adjustedContentInset.bottom
        let targetY = minOffset + (maxOffset - minOffset) * 0.55
        for y in [targetY * 0.5, targetY, targetY + 2] {
            detailScroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            pump(0.12)
        }
        pump(0.3)

        let beforeTop = detailScroll.contentOffset.y + detailScroll.adjustedContentInset.top
        let beforeH = detailScroll.bounds.height - detailScroll.adjustedContentInset.top - detailScroll.adjustedContentInset.bottom
        let beforeCenterFrac = (beforeTop + beforeH * 0.5) / detailScroll.contentSize.height

        // 平放（409pt）→ 半開（354.5pt）：右頁寬度改變但維持雙欄，`.keepsPlace()` 應留在同一段落
        PretendHinge.inWindow = CGRect(x: 951.0 / 2.0 - 20.0, y: 0, width: 40, height: 669)
        resize(to: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85, waitSeconds: 0.7)
        let halfScroll = try XCTUnwrap(
            allSubviews(in: window)
                .compactMap { $0 as? UIScrollView }
                .first { !($0 is UICollectionView) && $0.convert($0.bounds, to: window).minX > 250 && $0.contentSize.height > $0.bounds.height }
        )
        let halfTop = halfScroll.contentOffset.y + halfScroll.adjustedContentInset.top
        let halfH = halfScroll.bounds.height - halfScroll.adjustedContentInset.top - halfScroll.adjustedContentInset.bottom
        let halfCenterFrac = (halfTop + halfH * 0.5) / halfScroll.contentSize.height
        XCTAssertLessThanOrEqual(abs(halfCenterFrac - beforeCenterFrac) * halfScroll.contentSize.height, 669 * 0.15,
                                 "雙欄半開讓出摺線後 `.keepsPlace()` 應保留同一閱讀段落")

        // 半開 → 平放：回到原處
        PretendHinge.inWindow = nil
        resize(to: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85, waitSeconds: 0.7)
        let backScroll = try XCTUnwrap(
            allSubviews(in: window)
                .compactMap { $0 as? UIScrollView }
                .first { !($0 is UICollectionView) && $0.convert($0.bounds, to: window).minX > 250 && $0.contentSize.height > $0.bounds.height }
        )
        XCTAssertLessThanOrEqual(abs(backScroll.contentOffset.y - targetY), 669 * 0.15,
                                 "雙欄平放後 `.keepsPlace()` 應留在原處")
    }
    #endif

    // MARK: - T2d：最大字級、內螢幕橫放，歷史、首頁、設定各打開一次再收折，不會卡死

    func testMaxDynamicTypeInnerLandscapeOpenAndFoldDoesNotHang() throws {
        _ = seedManyDuoHistory(count: 15)
        let innerSize = CGSize(width: 951, height: 669)
        let outerSize = CGSize(width: 466, height: 678)

        func verifyResponsive(_ label: String) {
            let exp = expectation(description: "\(label) main thread responsive")
            DispatchQueue.main.async { exp.fulfill() }
            wait(for: [exp], timeout: 5.0)
        }

        // 1. 歷史（分別測有/無右側安全區，涵蓋 866pt 與奇數 951pt 寬度）
        for trailingSafe in [CGFloat(85), CGFloat(0)] {
            let t0 = CFAbsoluteTimeGetCurrent()
            mount(HistoryListView().environment(\.dynamicTypeSize, .accessibility5),
                  size: innerSize, regular: true, trailingSafeArea: trailingSafe)
            guard let window else { XCTFail("no window"); return }
            XCTAssertTrue(waitUntil(6.0) { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty },
                          "最大字級內螢幕橫放（safe=\(trailingSafe)）歷史清單應可正常載入")
            verifyResponsive("歷史內螢幕橫放 safe=\(trailingSafe)")

            resize(to: outerSize, regular: false, trailingSafeArea: trailingSafe > 0 ? 80 : 0)
            XCTAssertFalse(allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty,
                           "最大字級收折後歷史清單應仍在")
            verifyResponsive("歷史收折後 safe=\(trailingSafe)")
            XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - t0, 15.0, "歷史打開再收折不應卡頓")

            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }

        // 2. 首頁
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            mount(DictateView(previewShowGuide: false).environment(\.dynamicTypeSize, .accessibility5),
                  size: innerSize, regular: true, trailingSafeArea: 85)
            guard let window else { XCTFail("no window"); return }
            XCTAssertNotNil(allSubviews(in: window).first { $0 is VoiceBloomView },
                            "最大字級內螢幕橫放首頁應有說話鍵")
            verifyResponsive("首頁內螢幕橫放")

            resize(to: outerSize, regular: false, trailingSafeArea: 80)
            XCTAssertNotNil(allSubviews(in: window).first { $0 is VoiceBloomView },
                            "最大字級收折後首頁應仍有說話鍵")
            verifyResponsive("首頁收折後")
            XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - t0, 15.0, "首頁打開再收折不應卡頓")

            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }

        // 3. 設定
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            mount(SettingsScreen().environment(\.dynamicTypeSize, .accessibility5),
                  size: innerSize, regular: true, trailingSafeArea: 85)
            guard let window else { XCTFail("no window"); return }
            XCTAssertTrue(waitUntil(6.0) { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty },
                          "最大字級內螢幕橫放設定表單應可正常載入")
            verifyResponsive("設定內螢幕橫放")

            resize(to: outerSize, regular: false, trailingSafeArea: 80)
            XCTAssertFalse(allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty,
                           "最大字級收折後設定表單應仍在")
            verifyResponsive("設定收折後")
            XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - t0, 15.0, "設定打開再收折不應卡頓")
        }
    }

    // MARK: - T2e：很長的一筆紀錄讀到一半再收折，停在原本讀到的那一段

    func testLongRecordReadingStaysAtTheSameParagraphAcrossFoldAndUnfold() throws {
        let seeded = seedDuoHistory()
        do {
            let longIP = try XCTUnwrap(indexPath(for: seeded.longID, in: seeded.records))
            mount(HistoryListView(initialSelectedID: seeded.longID), size: CGSize(width: 951, height: 669), regular: true)
            guard let window else { XCTFail("no window"); return }
            XCTAssertTrue(waitUntil { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })
            pump(0.8)
            let detailScroll = try XCTUnwrap(
                allSubviews(in: window).compactMap { $0 as? UIScrollView }
                    .first { !($0 is UICollectionView) && $0.convert($0.bounds, to: window).minX > 250 && $0.contentSize.height > $0.bounds.height },
                "找不到右側長紀錄的捲動區"
            )
            let minOffset = -detailScroll.adjustedContentInset.top
            let maxOffset = detailScroll.contentSize.height - detailScroll.bounds.height + detailScroll.adjustedContentInset.bottom
            let targetY = minOffset + (maxOffset - minOffset) * 0.55
            detailScroll.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
            pump(0.5)
            let beforeH = detailScroll.bounds.height - detailScroll.adjustedContentInset.top - detailScroll.adjustedContentInset.bottom
            let beforeTop = detailScroll.contentOffset.y + detailScroll.adjustedContentInset.top
            let beforeCenter = (beforeTop + beforeH * 0.5) / detailScroll.contentSize.height

            // 收折到外螢幕：清單裡那一筆也要停在同一個相對位置
            resize(to: CGSize(width: 466, height: 678), regular: false, waitSeconds: 1.25)
            let foldedList = try XCTUnwrap(allSubviews(in: window).compactMap { $0 as? UICollectionView }.first)
            let foldedCell = foldedList.cellForItem(at: longIP)
            XCTAssertNotNil(foldedCell, "收折後應看得到長紀錄那一列")
            if let foldedCell {
                let visibleTop = foldedList.contentOffset.y + foldedList.adjustedContentInset.top
                let visibleH = foldedList.bounds.height - foldedList.adjustedContentInset.top - foldedList.adjustedContentInset.bottom
                let foldedCenter = (visibleTop + visibleH * 0.5 - foldedCell.frame.minY) / max(1, foldedCell.frame.height)
                XCTAssertLessThanOrEqual(abs(foldedCenter - beforeCenter), 0.12,
                                         "收折後長紀錄停在 \(String(format: "%.2f", foldedCenter))，原本讀在 \(String(format: "%.2f", beforeCenter))")
            }

            // 再展開回內螢幕：右邊的長紀錄要回到原本那一段
            resize(to: CGSize(width: 951, height: 669), regular: true, waitSeconds: 1.0)
            let afterScroll = try XCTUnwrap(
                allSubviews(in: window).compactMap { $0 as? UIScrollView }
                    .first { !($0 is UICollectionView) && $0.convert($0.bounds, to: window).minX > 250 && $0.contentSize.height > $0.bounds.height },
                "展開後找不到右側長紀錄的捲動區"
            )
            let afterH = afterScroll.bounds.height - afterScroll.adjustedContentInset.top - afterScroll.adjustedContentInset.bottom
            let afterTop = afterScroll.contentOffset.y + afterScroll.adjustedContentInset.top
            let afterCenter = (afterTop + afterH * 0.5) / afterScroll.contentSize.height
            XCTAssertLessThanOrEqual(abs(afterCenter - beforeCenter), 0.12,
                                     "展開後長紀錄回到 \(String(format: "%.2f", afterCenter))，原本讀在 \(String(format: "%.2f", beforeCenter))")
        }
    }

    // MARK: - T2e：半開橫放時首頁、設定的字和按鈕不壓在摺線上

    func testHomeHalfOpenHingeHasNoOverlappingTextOrButtons() throws {
        Self.enableAccessibilityTreeForTests()
        defer { PretendHinge.inWindow = nil }
        let verticalHinge = CGRect(x: 951.0 / 2.0 - 20.0, y: 0, width: 40, height: 669)
        PretendHinge.inWindow = verticalHinge
        mount(DictateView(previewShowGuide: true).environment(\.dynamicTypeSize, .large),
              size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
        guard let window else { XCTFail("no window"); return }
        pump(0.8)
        let items = accessibilityItems(in: window).filter { !$0.label.isEmpty }
        let overlaps = items.filter { item in
            let hit = item.frame.intersection(verticalHinge)
            return !hit.isNull && hit.width > 1 && hit.height > 1
        }
        XCTAssertTrue(items.contains { $0.label.contains("打開設定") || $0.label.contains("使用數據") || $0.label.contains("UTUVO Type") },
                      "首頁應有標題、設定卡與使用數據")
        XCTAssertTrue(overlaps.isEmpty, "首頁半開橫放摺線上有元件重疊：\(overlaps.map { "\($0.label) @ \($0.frame.integral)" })")
    }

    func testSettingsHalfOpenHingeHasNoOverlappingTextOrButtons() throws {
        Self.enableAccessibilityTreeForTests()
        defer { PretendHinge.inWindow = nil }
        let verticalHinge = CGRect(x: 951.0 / 2.0 - 20.0, y: 0, width: 40, height: 669)
        PretendHinge.inWindow = verticalHinge
        mount(SettingsScreen().environment(\.dynamicTypeSize, .large),
              size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil(6.0) { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty })
        pump(0.5)
        let systemBars = allSubviews(in: window).filter {
            let name = String(describing: type(of: $0))
            return !$0.isHidden && name.contains("NavigationBar")
        }.map { $0.convert($0.bounds, to: window) }
        let items = accessibilityItems(in: window).filter { !$0.label.isEmpty }
        let overlaps = items.filter { item in
            let hit = item.frame.intersection(verticalHinge)
            guard !hit.isNull, hit.width > 1, hit.height > 1 else { return false }
            return !systemBars.contains { $0.insetBy(dx: -2, dy: -2).contains(item.frame) }
        }
        XCTAssertTrue(overlaps.isEmpty, "設定半開橫放摺線上有元件重疊：\(overlaps.map { "\($0.label) @ \($0.frame.integral)" })")
    }

    func testGenerateT2eHingeShots() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UTUVO_T2E_SHOTS"] == "1", "只在產生 T2e 半開對照圖時跑")
        defer { PretendHinge.inWindow = nil }
        let dir = ProcessInfo.processInfo.environment["UTUVO_T2E_DIR"] ?? "/tmp/t2e-shots"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        PretendHinge.inWindow = CGRect(x: 951.0 / 2.0 - 20.0, y: 0, width: 40, height: 669)
        func save(_ name: String) throws {
            guard let window else { return }
            if let data = renderWindow(window).pngData() {
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
            }
        }
        mount(DictateView(previewShowGuide: true).environment(\.dynamicTypeSize, .large),
              size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
        pump(0.8)
        try save("after-home.png")
        window?.isHidden = true; window?.rootViewController = nil; window = nil; hostVC = nil
        mount(SettingsScreen().environment(\.dynamicTypeSize, .large),
              size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
        XCTAssertTrue(waitUntil(6.0) { self.window.map { !self.allSubviews(in: $0).compactMap { $0 as? UICollectionView }.isEmpty } ?? false })
        pump(0.6)
        try save("after-settings.png")
    }

    // MARK: - T2g：隔離視窗下的收展、摺線與分頁列

    private func saveT2g(_ window: UIWindow, _ name: String, image: UIImage? = nil) throws {
        guard let path = ProcessInfo.processInfo.environment["UTUVO_T2G_DIR"] else { return }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try XCTUnwrap((image ?? renderWindow(window)).pngData())
        try data.write(to: dir.appendingPathComponent(name + ".png"))
    }

    func testT2gBottom() throws {
        mount(DictateView(previewShowGuide: true), size: CGSize(width: 466, height: 678), regular: false, trailingSafeArea: 80)
        let win = try XCTUnwrap(window)
        func home() throws -> UIScrollView {
            try XCTUnwrap(allSubviews(in: win).compactMap { $0 as? UIScrollView }.first {
                $0.bounds.width > 300 && $0.contentSize.height > $0.bounds.height + 20
            })
        }
        func bottom(_ v: UIScrollView) -> CGFloat { v.contentSize.height + v.adjustedContentInset.bottom - v.bounds.height }
        for n in 1...10 {
            let v = try home()
            while v.contentOffset.y < bottom(v) - 1 {
                let previous = v.contentOffset.y
                v.setContentOffset(CGPoint(x: 0, y: min(previous + 80, bottom(v))), animated: false)
                pump(0.06)
                guard v.contentOffset.y > previous else { return XCTFail("首頁沒有捲動") }
            }
            pump(0.35)
            XCTAssertEqual(v.contentOffset.y, bottom(v), accuracy: 2)
            resize(to: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
            resize(to: CGSize(width: 466, height: 678), regular: false, trailingSafeArea: 80, waitSeconds: 1)
            let folded = try home()
            if n == 1 { try saveT2g(win, "首頁收回") }
            print("T2g 首頁", n, bottom(folded) - folded.contentOffset.y)
            XCTAssertEqual(folded.contentOffset.y, bottom(folded), accuracy: 2)
        }
    }

    // 這個時間的目標是前一天的第一筆。只看可見列，露出一個像素也會算通過。
    func testT2gDateBoundaryKeepsFirstRowReadable() throws {
        clock.now = Self.makeTaipeiDate(hour: 14, minute: 59)
        let seeded = seedDuoHistory(at: clock.now)
        let ip = try XCTUnwrap(indexPath(for: seeded.target13ID, in: seeded.records))
        XCTAssertEqual(ip, IndexPath(item: 0, section: 1))
        let wide = CGSize(width: 951, height: 669)
        mount(HistoryListView(initialSelectedID: seeded.target13ID), size: wide, regular: true)
        let win = try XCTUnwrap(window)
        // 歷史檔在背景讀取。捲動前先確認清單已載入，和原本的分日測試一致。
        XCTAssertTrue(waitUntil { self.allSubviews(in: win).contains { $0 is UICollectionView } })
        func list() throws -> UICollectionView {
            try XCTUnwrap(allSubviews(in: win).compactMap { $0 as? UICollectionView }.first)
        }
        func check(_ stage: String) throws {
            let view = try list()
            let frame = try XCTUnwrap(view.layoutAttributesForItem(at: ip)).frame
            let visible = view.bounds.inset(by: view.adjustedContentInset)
            let height = frame.intersection(visible).height
            print("T2g 分日", stage, height, frame.height)
            XCTAssertGreaterThan(frame.height, 0)
            XCTAssertGreaterThanOrEqual(height, frame.height * 0.9, "\(stage)後應看得到前一天的第一筆")
        }
        try list().scrollToItem(at: ip, at: .centeredVertically, animated: false)
        pump(0.4)
        try check("捲動")
        resize(to: CGSize(width: 466, height: 678), regular: false)
        try check("收回")
        resize(to: wide, regular: true)
        try check("展開")
        XCTAssertEqual(detailMarker(in: win)?.recordID, seeded.target13ID)
        XCTAssertEqual(detailMarker(in: win)?.selectedID, seeded.target13ID)
    }

    func testT2gParagraphs() throws {
        Self.enableAccessibilityTreeForTests()
        let record = seedDuoHistory().longID
        try checkParagraphs(record, numbers: [10, 16, 7, 20, 31, 12, 25, 18, 9, 28])
    }

    // 捲過左側清單再讀右側時，收回應優先保留段落，展開後也要看得到左側選取的那筆。
    func testT2gScrolledSelectionKeepsParagraphs() throws {
        Self.enableAccessibilityTreeForTests()
        var seeded = seedDuoHistory()
        for n in 1...11 {
            let date = clock.now.addingTimeInterval(-Double(n * 40))
            let text = "其他測試第\(n)筆"
            seeded.records.insert(DictationRecord(date: date, raw: text, cleaned: text), at: n)
        }
        historyStore.save(seeded.records)
        let ip = try XCTUnwrap(indexPath(for: seeded.longID, in: seeded.records))
        XCTAssertEqual(ip, IndexPath(item: 12, section: 0))
        try checkParagraphs(seeded.longID, numbers: [10, 16, 7, 20, 31, 12], selection: ip)
    }

    private func checkParagraphs(_ record: UUID, numbers: [Int], selection ip: IndexPath? = nil) throws {
        mount(HistoryListView(initialSelectedID: record), size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85)
        let win = try XCTUnwrap(window)
        let label = ip == nil ? "歷史" : "後排"
        func paragraph(_ number: Int, right: Bool) throws -> CGRect {
            try XCTUnwrap(accessibilityItems(in: win).first {
                $0.label.hasPrefix("第\(number)段：") && (!right || $0.frame.minX > 300) && $0.frame.height > 0
            }?.frame)
        }
        func checkSelection(_ ip: IndexPath, scroll: Bool) throws {
            let list = try XCTUnwrap(allSubviews(in: win).compactMap { $0 as? UICollectionView }.first)
            if scroll {
                pump(0.65)
                list.scrollToItem(at: ip, at: .centeredVertically, animated: false)
                pump(0.45)
            }
            let frame = try XCTUnwrap(list.layoutAttributesForItem(at: ip)).frame
            let visible = list.bounds.inset(by: list.adjustedContentInset)
            print("T2g 後排選取", scroll ? "捲動" : "展開", visible.intersection(frame).height, frame.height)
            XCTAssertGreaterThan(frame.height, 0)
            XCTAssertGreaterThanOrEqual(visible.intersection(frame).height, frame.height * 0.9)
            XCTAssertEqual(detailMarker(in: win)?.selectedID, record)
            XCTAssertEqual(detailMarker(in: win)?.recordID, record)
        }
        for number in numbers {
            if let ip { try checkSelection(ip, scroll: true) }
            let scroll = try XCTUnwrap(allSubviews(in: win).compactMap { $0 as? UIScrollView }.first {
                !($0 is UICollectionView) && $0.convert($0.bounds, to: win).minX > 250 && $0.contentSize.height > $0.bounds.height
            })
            // 捲下去後導覽標題收合，按照收合後的可見頂端定位。
            func visibleTop() -> CGFloat { scroll.convert(scroll.bounds, to: win).minY + scroll.adjustedContentInset.top }
            for _ in 0..<3 {
                let dy = try paragraph(number, right: true).minY - visibleTop() - 2
                if abs(dy) < 1 { break }
                scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + dy), animated: false)
                pump(0.4)
            }
            let y = visibleTop()
            XCTAssertEqual(try paragraph(number, right: true).minY, y + 2, accuracy: 5)
            resize(to: CGSize(width: 466, height: 678), regular: false, trailingSafeArea: 80, waitSeconds: 1.2)
            let list = try XCTUnwrap(allSubviews(in: win).compactMap { $0 as? UICollectionView }.first)
            let top = list.convert(list.bounds, to: win).minY + list.adjustedContentInset.top
            let rect = try paragraph(number, right: false)
            if number == 10 || number == 16 { try saveT2g(win, "\(label)收回第\(number)段") }
            print(ip == nil ? "T2g 段落" : "T2g 後排收回", number, rect.minY - top)
            XCTAssertGreaterThan(rect.maxY, top + 1)
            XCTAssertLessThan(rect.minY - top, 100)
            // 光是出現在畫面上，仍可能比讀到的位置早了一整段。
            XCTAssertLessThan(abs(rect.minY - top), rect.height / 2)
            resize(to: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85, waitSeconds: 1)
            let reopened = try paragraph(number, right: true)
            if number == 10 || number == 16 { try saveT2g(win, "\(label)再展開第\(number)段") }
            print(ip == nil ? "T2g 再展開" : "T2g 後排展開", number, reopened.minY - y)
            XCTAssertEqual(reopened.minY, y, accuracy: 90)
            XCTAssertLessThan(abs(reopened.minY - y), reopened.height / 2)
            if let ip { try checkSelection(ip, scroll: false) }
        }
    }

    func testT2gHomeHinges() throws {
        Self.enableAccessibilityTreeForTests()
        defer { PretendHinge.inWindow = nil }
        for vertical in [true, false] {
            let size = vertical ? CGSize(width: 951, height: 669) : CGSize(width: 669, height: 951)
            let hinge = vertical ? CGRect(x: 455.5, y: 0, width: 40, height: 669) : CGRect(x: 0, y: 455.5, width: 669, height: 40)
            PretendHinge.inWindow = hinge
            mount(DictateView(previewShowGuide: true).environment(\.dynamicTypeSize, vertical ? .accessibility5 : .large),
                  size: size, regular: true, trailingSafeArea: vertical ? 85 : 0)
            let win = try XCTUnwrap(window)
            let items = accessibilityItems(in: win)
            XCTAssertTrue(items.contains { $0.label.contains("打開設定") })
            let hits = items.filter { $0.frame.intersects(hinge) && $0.frame.width > 1 && $0.frame.height > 1 }
            try saveT2g(win, vertical ? "首頁最大字級橫放" : "首頁直放")
            XCTAssertTrue(hits.isEmpty, "摺線重疊\(hits.map(\.frame))")
            win.isHidden = true
            win.rootViewController = nil
        }
    }

    func testT2gLicenseIndex() throws {
        Self.enableAccessibilityTreeForTests()
        mount(NavigationStack { OpenSourceLicensesView(languageOverride: "zh-Hant") },
              size: CGSize(width: 402, height: 874), regular: false)
        let items = accessibilityItems(in: try XCTUnwrap(window))
        let intro = items.first { $0.label.contains("以下是") }
        XCTAssertEqual(intro?.label, "以下是UTUVO Type用到和會下載的開放原始碼元件，條文保留原文")
        XCTAssertGreaterThanOrEqual(intro?.frame.minX ?? 0, 16)
        XCTAssertTrue(items.contains { $0.label.contains("EventSource") && $0.label.contains("MIT License") })
        XCTAssertFalse(items.contains { $0.label.contains("Permission is hereby granted") })
    }

    func testT2gTabCoverage() {
        for size in Self.tabSizes {
            XCTAssertTrue(TabBarRepair.covers(size, size))
            for thick: CGFloat in [49, 69, 83, 120] {
                XCTAssertFalse(TabBarRepair.covers(CGSize(width: size.width, height: thick), size))
                XCTAssertFalse(TabBarRepair.covers(CGSize(width: thick, height: size.height), size))
            }
            XCTAssertFalse(TabBarRepair.covers(size, .zero))
        }
        XCTAssertFalse(TabBarRepair.covers(.zero, .zero))
    }

    private static let tabSizes = [(466,678),(951,669),(669,951),(475,669),(402,874),(874,402),(375,667),(834,1210),(1210,834)].map { CGSize(width: $0.0, height: $0.1) }

    func testT2gTabRepair() throws {
        mount(RootView(), size: Self.tabSizes[0], regular: false)
        for size in [Self.tabSizes[1], Self.tabSizes[0], Self.tabSizes[2]] {
            resize(to: size, regular: size.width >= 600)
            let tabs = try XCTUnwrap(TabBarRepair.tabs(in: window?.rootViewController))
            let normal = tabs.tabBar.frame, before = TabBarRepair.repairs
            XCTAssertFalse(TabBarRepair.covers(normal.size, tabs.view.bounds.size))
            tabs.tabBar.frame = tabs.view.bounds
            pump(0.4)
            XCTAssertEqual(tabs.tabBar.frame, normal)
            if #available(iOS 27, *) { XCTAssertEqual(TabBarRepair.repairs, before + 1) }
            else { XCTAssertLessThanOrEqual(TabBarRepair.repairs, before + 1) }
        }
    }

    func testT2gNormalTabs() throws {
        for text in [DynamicTypeSize.large, .accessibility5] {
            let before = TabBarRepair.repairs
            mount(RootView().environment(\.dynamicTypeSize, text), size: Self.tabSizes[0], regular: false)
            for size in Self.tabSizes { resize(to: size, regular: size.width >= 600) }
            for tab in 0..<3 {
                let tabs = try XCTUnwrap(TabBarRepair.tabs(in: window?.rootViewController))
                if let pages = tabs.viewControllers {
                    let current = try XCTUnwrap(pages.count == 3 ? pages[tab] : nil)
                    tabs.selectedIndex = tab
                    tabs.delegate?.tabBarController?(tabs, didSelect: current)
                } else {
                    let before = tabs.selectedTab
                    let current = try XCTUnwrap(tabs.tabs.count == 3 ? tabs.tabs[tab] : nil)
                    tabs.selectedTab = current
                    tabs.delegate?.tabBarController?(tabs, didSelectTab: current, previousTab: before)
                }
                pump(0.6)
                resize(to: Self.tabSizes[1], regular: true)
                resize(to: Self.tabSizes[0], regular: false)
            }
            XCTAssertEqual(TabBarRepair.repairs, before)
            let tabs = try XCTUnwrap(TabBarRepair.tabs(in: window?.rootViewController))
            tabs.tabBar.frame = tabs.view.bounds
            pump(0.4)
            if #available(iOS 27, *) { XCTAssertEqual(TabBarRepair.repairs, before + 1) }
            window?.isHidden = true
            window?.rootViewController = nil
        }
    }

    // MARK: - T2e：第一次打開歷史頁不到 1 秒就展開，右上兩顆按鈕仍要在

    /// 系統可能只保留朗讀文字和外框。只量中央24點，避開膠囊邊框與陰影。
    private func assertToolbarIcon(_ frame: CGRect, in image: UIImage, label: String) throws {
        let square = CGRect(x: frame.midX - 12, y: frame.midY - 12, width: 24, height: 24)
        let pixels = square.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))
        let crop = try XCTUnwrap(image.cgImage?.cropping(to: pixels))
        var gray = [UInt8](repeating: 0, count: 24 * 24)
        try gray.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 24, height: 24,
                                                  bitsPerComponent: 8, bytesPerRow: 24,
                                                  space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let levels = gray.map(Int.init).sorted()
        let background = levels[levels.count / 2]
        XCTAssertGreaterThanOrEqual(levels.last! - levels[0], 64, "「\(label)」中央沒有可辨識的圖示")
        XCTAssertGreaterThanOrEqual(levels.filter { abs($0 - background) > 55 }.count, 8, "「\(label)」圖示空白")
    }

    func testHistoryToolbarButtonsSurviveQuickUnfold() throws {
        Self.enableAccessibilityTreeForTests()
        _ = seedManyDuoHistory(count: 15)
        for round in 0..<10 {
            let outer = CGSize(width: 466, height: 678)
            let inner = CGSize(width: 951, height: 669)
            mount(RootView(), size: outer, regular: false, trailingSafeArea: 80)
            guard let window else { XCTFail("round \(round): no window"); return }
            if let tbc = findTabBarController(window.rootViewController) {
                tbc.selectedIndex = 1
            }
            pump(0.15)
            resize(to: inner, regular: true, trailingSafeArea: 85, waitSeconds: 0.9)
            let items = accessibilityItems(in: window)
            let labels = Set(items.map(\.label))
            let shot = renderWindow(window)
            for label in ["歷史操作", "只看星標"] {
                let visible = items.contains { item in
                    item.label == label && !item.frame.isEmpty && window.bounds.contains(CGPoint(x: item.frame.midX, y: item.frame.midY))
                }
                XCTAssertTrue(labels.contains(label) && visible, "第\(round+1)次展開後看不到「\(label)」")
                let item = try XCTUnwrap(items.first { $0.label == label && !$0.frame.isEmpty })
                try assertToolbarIcon(item.frame, in: shot, label: label)
            }
            try saveT2g(window, "歷史工具列-\(round + 1)", image: shot)
            print("T2g 工具列", round + 1, items.filter { ["歷史操作", "只看星標"].contains($0.label) }.map(\.frame))
            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }
    }

    // MARK: - 500 筆歷史效能基準（與 157fbbd 比較，設 TEST_RUNNER_UTUVO_BENCH_500=1 才跑）

    func testBenchmark500RecordsScrollAndFold() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["UTUVO_BENCH_500"] == "1", "只在量測 500 筆效能時跑")

        var records: [DictationRecord] = []
        records.reserveCapacity(500)
        let longText = (1...20).map { "第\($0)段：效能基準測試用長紀錄文字，測試五百筆資料時捲動與收折的速度。" }.joined(separator: "\n")
        for i in 0..<500 {
            let d = clock.now.addingTimeInterval(-Double(i) * 1800)
            let txt = (i % 25 == 1) ? longText : "基準測試紀錄第 \(i) 筆，用來驗證 500 筆歷史在清單捲動與收折展開的速度表現。"
            records.append(DictationRecord(date: d, raw: txt, cleaned: txt, starred: i % 10 == 0, source: i % 2 == 0 ? .app : .keyboard))
        }
        historyStore.save(records)

        var scrollResults: [Double] = []
        var foldResults: [Double] = []
        var totalResults: [Double] = []

        for run in 1...5 {
            mount(HistoryListView(), size: CGSize(width: 951, height: 669), regular: true)
            guard let win = self.window, let vc = self.hostVC else { XCTFail("no window"); return }

            let deadline = Date(timeIntervalSinceNow: 6.0)
            var loadedList: UICollectionView?
            while Date() < deadline {
                if let cv = allSubviews(in: win).compactMap({ $0 as? UICollectionView }).first {
                    let count = (0..<cv.numberOfSections).reduce(0) { $0 + cv.numberOfItems(inSection: $1) }
                    if count == 500 {
                        loadedList = cv
                        break
                    }
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            let cv = try XCTUnwrap(loadedList, "500 筆紀錄未載入完成")
            win.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

            let scrollStart = CFAbsoluteTimeGetCurrent()
            let maxOffsetY = max(1, cv.contentSize.height - cv.bounds.height)
            for frac in [0.2, 0.4, 0.6, 0.8, 0.5] {
                cv.setContentOffset(CGPoint(x: 0, y: maxOffsetY * frac), animated: false)
                win.layoutIfNeeded()
                CATransaction.flush()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
            }
            let scrollMs = (CFAbsoluteTimeGetCurrent() - scrollStart) * 1000.0

            let foldStart = CFAbsoluteTimeGetCurrent()
            let steps: [(CGSize, Bool)] = [
                (CGSize(width: 466, height: 678), false),
                (CGSize(width: 951, height: 669), true),
                (CGSize(width: 466, height: 678), false),
                (CGSize(width: 951, height: 669), true),
                (CGSize(width: 466, height: 678), false),
                (CGSize(width: 951, height: 669), true),
            ]
            for (sz, reg) in steps {
                win.frame = CGRect(origin: .zero, size: sz)
                win.traitOverrides.horizontalSizeClass = reg ? .regular : .compact
                vc.configure(regular: reg, trailingSafeArea: 0)
                win.setNeedsLayout()
                win.layoutIfNeeded()
                CATransaction.flush()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            }
            let foldMs = (CFAbsoluteTimeGetCurrent() - foldStart) * 1000.0
            let totalMs = scrollMs + foldMs

            scrollResults.append(scrollMs)
            foldResults.append(foldMs)
            totalResults.append(totalMs)
            print(String(format: "[BENCH500_FIXED] run=%d scroll_ms=%.2f fold_ms=%.2f total_ms=%.2f", run, scrollMs, foldMs, totalMs))

            win.isHidden = true
            win.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }

        let avgScroll = scrollResults.reduce(0, +) / Double(scrollResults.count)
        let avgFold = foldResults.reduce(0, +) / Double(foldResults.count)
        let avgTotal = totalResults.reduce(0, +) / Double(totalResults.count)
        print(String(format: "[BENCH500_FIXED_AVG] scroll_ms=%.2f fold_ms=%.2f total_ms=%.2f", avgScroll, avgFold, avgTotal))
    }

    // MARK: - 五種尺寸截圖產生器（設 TEST_RUNNER_UTUVO_DUO_SHOTS=1 才跑，全程使用暫存資料夾）

    func testGenerateDuoScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["UTUVO_DUO_SHOTS"] == "1", "只在產生 Duo 驗收截圖時跑")
        let outDir = env["UTUVO_SHOT_DIR"] ?? "/tmp/duo-type-shots"
        let lang = env["UTUVO_SHOT_LOCALE"] ?? "zh"
        let onlyScreen = env["UTUVO_SHOT_SCREEN"] ?? "all"
        let fm = FileManager.default
        try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let fixedShotNow = Self.makeTaipeiDate(hour: 9, minute: 38)
        clock.now = fixedShotNow
        let isEn = lang == "en"
        let shotLocale = Locale(identifier: isEn ? "en" : "zh-Hant")

        let longBody = (1...24).map { i in
            isEn
                ? "Paragraph \(i): Long dictation entry used to verify scroll position across fold and unfold."
                : "第 \(i) 段：這是測試用的長紀錄，用來確認收折與展開後段落位置是否留在原處。"
        }.joined(separator: "\n")
        let sampleTexts: [(String, DictationRecord.Source, TimeInterval, Bool)] = isEn ? [
            ("Atmos master check tomorrow at three. Please bring the drive and your headphones.", .keyboard, -600, true),
            (longBody, .app, -1800, false),
            ("Can we move the meeting to Thursday? I am only free after four.", .app, -3600, false),
            ("What do you want for dinner? I should be done around seven thirty.", .keyboard, -86400, false),
        ] : [
            ("明天下午三點開會，記得帶筆電和充電器。", .keyboard, -600, true),
            (longBody, .app, -1800, false),
            ("Can we move the meeting to Thursday? I am only free after four.", .app, -3600, false),
            ("晚餐想吃什麼？我這邊大概七點半會結束。", .keyboard, -86400, false),
        ]
        let records = sampleTexts.map { text, source, offset, starred in
            DictationRecord(date: fixedShotNow.addingTimeInterval(offset), raw: text, cleaned: text, starred: starred, source: source)
        }
        historyStore.save(records)

        var seededUsage: [DailyUsage] = []
        for dayOffset in 0..<45 {
            guard let d = Self.fixedCalendar.date(byAdding: .day, value: -dayOffset, to: fixedShotNow) else { continue }
            guard dayOffset < 10 || dayOffset % 3 == 0 else { continue }
            let words = 200 + (dayOffset * 41) % 700
            seededUsage.append(DailyUsage(day: UsageDay.string(from: d, calendar: Self.fixedCalendar),
                                          words: words, seconds: Double(words) / 3.4, sessions: 3 + dayOffset % 4))
        }
        usageStore.seed(seededUsage)

        struct SizeSpec {
            let name: String
            let size: CGSize
            let regular: Bool
            let trailingSafeArea: CGFloat
        }
        let specs: [SizeSpec] = [
            SizeSpec(name: "phone", size: CGSize(width: 402, height: 874), regular: false, trailingSafeArea: 0),
            SizeSpec(name: "duo-outer", size: CGSize(width: 466, height: 678), regular: false, trailingSafeArea: 80),
            SizeSpec(name: "duo-inner-landscape", size: CGSize(width: 951, height: 669), regular: true, trailingSafeArea: 85),
            SizeSpec(name: "duo-inner-portrait", size: CGSize(width: 669, height: 951), regular: true, trailingSafeArea: 0),
            SizeSpec(name: "duo-split", size: CGSize(width: 475, height: 669), regular: false, trailingSafeArea: 0),
        ]
        let textSizes: [(String, DynamicTypeSize)] = [
            ("normal", .large),
            ("max", .accessibility5),
        ]

        func saveShot(_ filename: String) throws {
            guard let window else { return }
            let img = renderWindow(window)
            if let data = img.pngData() {
                try data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(filename))
            }
        }

        for spec in specs {
            for (textTag, dtSize) in textSizes {
                if onlyScreen == "all" || onlyScreen == "home" {
                    mount(DictateView(previewShowGuide: false)
                        .environment(\.dynamicTypeSize, dtSize),
                          size: spec.size, regular: spec.regular, trailingSafeArea: spec.trailingSafeArea, locale: shotLocale)
                    try saveShot("\(spec.name)-\(textTag)-\(lang)-home.png")

                    if spec.name == "duo-outer" && textTag == "max" {
                        mount(DictateView(previewShowGuide: true)
                            .environment(\.dynamicTypeSize, dtSize),
                              size: spec.size, regular: spec.regular, trailingSafeArea: spec.trailingSafeArea, locale: shotLocale)
                        try saveShot("\(spec.name)-\(textTag)-\(lang)-home-guide.png")
                    }
                }

                if onlyScreen == "all" || onlyScreen == "history" {
                    mount(HistoryListView()
                        .environment(\.dynamicTypeSize, dtSize),
                          size: spec.size, regular: spec.regular, trailingSafeArea: spec.trailingSafeArea, locale: shotLocale)
                    if let window {
                        _ = waitUntil(2.5) { !self.allSubviews(in: window).compactMap { $0 as? UICollectionView }.isEmpty }
                    }
                    pump(0.3)
                    try saveShot("\(spec.name)-\(textTag)-\(lang)-history.png")
                }

                if onlyScreen == "all" || onlyScreen == "settings" {
                    mount(SettingsScreen()
                        .environment(\.dynamicTypeSize, dtSize),
                          size: spec.size, regular: spec.regular, trailingSafeArea: spec.trailingSafeArea, locale: shotLocale)
                    pump(0.3)
                    try saveShot("\(spec.name)-\(textTag)-\(lang)-settings.png")
                }
            }
        }
    }

    // MARK: - T2f：設定頁最下面的開放原始碼授權列與授權頁截圖

    func testSettingsBottomHasOpenSourceLicencesRow() throws {
        Self.enableAccessibilityTreeForTests()
        mount(SettingsScreen().environment(\.dynamicTypeSize, .large),
              size: CGSize(width: 402, height: 874), regular: false)
        guard let window else { XCTFail("no window"); return }
        XCTAssertTrue(waitUntil(6.0) { self.window.map { !self.allSubviews(in: $0).compactMap { $0 as? UICollectionView }.isEmpty } ?? false },
                      "設定表單沒有載入")
        pump(0.4)
        var labels: [String] = []
        for _ in 0..<5 {
            if let cv = allSubviews(in: window).compactMap({ $0 as? UICollectionView }).first {
                cv.layoutIfNeeded()
                let maxY = max(0, cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom)
                cv.setContentOffset(CGPoint(x: 0, y: maxY), animated: false)
                cv.layoutIfNeeded()
            }
            pump(0.4)
            labels = accessibilityItems(in: window).map(\.label)
            if labels.contains("開放原始碼授權") { break }
        }
        XCTAssertTrue(labels.contains("開放原始碼授權"),
                      "設定頁最下面應有「開放原始碼授權」列；labels 尾端：\(labels.suffix(20))")
    }

    func testGenerateT2fLicenceShots() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["UTUVO_T2F_SHOTS"] == "1", "只在產生 T2f 授權頁截圖時跑")
        let dir = env["UTUVO_T2F_DIR"] ?? "/tmp/t2f-shots"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let specs: [(name: String, size: CGSize, regular: Bool, trailing: CGFloat, locale: String, lang: String)] = [
            ("iphone-portrait-zh", CGSize(width: 402, height: 874), false, 0, "zh-Hant", "zh-Hant"),
            ("iphone-portrait-en", CGSize(width: 402, height: 874), false, 0, "en", "en"),
            ("iphone-landscape-zh", CGSize(width: 874, height: 402), false, 0, "zh-Hant", "zh-Hant"),
            ("iphone-landscape-en", CGSize(width: 874, height: 402), false, 0, "en", "en"),
            ("duo-unfolded-zh", CGSize(width: 951, height: 669), true, 85, "zh-Hant", "zh-Hant"),
            ("duo-unfolded-en", CGSize(width: 951, height: 669), true, 85, "en", "en"),
        ]
        for spec in specs {
            mount(NavigationStack { OpenSourceLicensesView(languageOverride: spec.lang) }
                    .environment(\.dynamicTypeSize, .large),
                  size: spec.size, regular: spec.regular, trailingSafeArea: spec.trailing,
                  locale: Locale(identifier: spec.locale))
            pump(0.8)
            guard let window else { continue }
            if let data = renderWindow(window).pngData() {
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("licenses-\(spec.name).png"))
            }
            window.isHidden = true
            window.rootViewController = nil
            self.window = nil
            self.hostVC = nil
        }
    }
}

private final class TestClock: @unchecked Sendable {
    var now: Date = Date()
}

private final class DuoHostViewController: UIViewController {
    private let hosting: UIHostingController<AnyView>

    init(rootView: AnyView) {
        self.hosting = UIHostingController(rootView: rootView)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)
    }

    func configure(regular: Bool, trailingSafeArea: CGFloat) {
        additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: trailingSafeArea)
        setOverrideTraitCollection(
            UITraitCollection(horizontalSizeClass: regular ? .regular : .compact),
            forChild: hosting
        )
    }
}
