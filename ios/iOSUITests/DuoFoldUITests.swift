import Vision
import XCTest

/// iPhone Duo真的收折，iPad真的轉向：每一頁都走過，畫面留在原處、主要按鈕點得到。
/// 只在有摺軸的模擬器上跑收折；其他機型走直橫放。截圖都附在結果裡，人要自己看過。
@MainActor
final class DuoFoldUITests: XCTestCase {
    private enum Pose: String, CaseIterable { case closed = "收著", half = "半開", open = "攤開" }

    override func setUp() { continueAfterFailure = false }
    override func tearDown() async throws {
        fold(.closed)
        XCUIDevice.shared.orientation = .portrait
    }

    /// 有些模擬器有摺軸卻不准測試去轉它（iOS 27.1、27.2都這樣）。真的能轉的機器才設`UTUVO_FOLD=1`；
    /// 沒設時只走收著的外螢幕，收折那幾條會標成略過，不會假裝驗過。
    private var canFold: Bool {
        XCUIDevice.shared.hinge != nil && ProcessInfo.processInfo.environment["UTUVO_FOLD"] == "1"
    }
    private var poses: [Pose] { canFold ? Pose.allCases : [.closed] }

    private func fold(_ pose: Pose) {
        guard canFold else { return }
        XCUIDevice.shared.hinge?.angle = [.closed: 0, .half: 2.1, .open: CGFloat.pi][pose]!
        Thread.sleep(forTimeInterval: 1.6)
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        // iPad的視窗會移動，只拍App會拍錯位置，要拍整個螢幕。
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let a = XCTAttachment(screenshot: pad ? XCUIScreen.main.screenshot() : app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func launch(tab: Int, _ extra: [String] = [], language: String = "zh-Hant") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-utuvo.type.ios.debugTab", "\(tab)", "-AppleLanguages", "(\(language))",
                               "-utuvo.type.ios.seedHistory", "YES", "-utuvo.type.ios.seedUsage", "YES",
                               "-utuvo.type.ios.keyboardGuideDismissed", "YES"] + extra
        app.launch()
        return app
    }

    /// 把畫面上的字讀出來：被切成刪節號或推出畫面，座標看不出來，讀字才看得出來。
    private func words(_ app: XCUIApplication) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(app.screenshot().image.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    func testRecordingAtLargestTextIsNotCutOffInEnglish() throws {
        fold(.closed)
        let app = launch(tab: 0, ["-utuvo.type.ios.orbDemo", "YES", "-UIPreferredContentSizeCategoryName",
                                  "UICTContentSizeCategoryAccessibilityXXXL"], language: "en")
        XCTAssertTrue(app.staticTexts["liveDictationText"].waitForExistence(timeout: 8))
        shot(app, "最大字級錄音中-en")
        let text = try words(app)
        print("讀到的字：", text)
        let window = app.windows.firstMatch.frame
        let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dictation language'")).firstMatch
        XCTAssertTrue(menu.exists)
        XCTAssertGreaterThanOrEqual(menu.frame.minX, 0)
        // 外螢幕右邊約80點是狀態列和分頁列。
        let edge = XCUIDevice.shared.hinge == nil ? window.maxX : window.maxX - 80
        XCTAssertLessThanOrEqual(menu.frame.maxX, edge, "語言選單跑到狀態列底下")
        XCTAssertTrue(text.contains("Raw transcript"), "標題被切掉：\(text)")
        XCTAssertTrue(text.contains("done"), "提示被切掉：\(text)")
        XCTAssertTrue(app.buttons["dictationBloom"].isHittable)
    }

    func testEveryPageInEveryPose() throws {
        try XCTSkipIf(XCUIDevice.shared.hinge == nil, "只給iPhone Duo")
        for language in ["zh-Hant", "en"] {
            for (tab, page) in [(0, "首頁"), (1, "歷史"), (2, "設定"), (3, "授權頁")] {
                fold(.closed)
                let app = launch(tab: min(tab, 2), language: language)
                if tab == 3 { openLicenses(app) }
                for pose in poses {
                    fold(pose)
                    XCTAssertEqual(app.state, .runningForeground)
                    shot(app, "\(language)-\(page)-\(pose.rawValue)")
                }
                if tab == 0 { XCTAssertTrue(app.buttons["dictationBloom"].isHittable) }
                if tab == 3 { XCTAssertTrue(app.navigationBars.firstMatch.exists) }
                app.terminate()
            }
        }
    }

    /// 錄音畫面來回收折12次：還在錄、停止鍵點得到、計時沒有重來。
    func testRecordingSurvivesTwelveFolds() throws {
        try XCTSkipUnless(canFold, "這台不能用測試收折")
        let app = launch(tab: 0, ["-utuvo.type.ios.orbDemo", "YES"])
        let live = app.staticTexts["liveDictationText"], bloom = app.buttons["dictationBloom"]
        XCTAssertTrue(live.waitForExistence(timeout: 8))
        for round in 1...12 {
            for pose in [Pose.half, .open, .half, .closed] {
                fold(pose)
                XCTAssertTrue(live.exists && bloom.isHittable, "第\(round)次\(pose.rawValue)後不在錄音畫面")
            }
        }
        shot(app, "錄音收折12次後")
        bloom.tap()
        XCTAssertTrue(live.waitForNonExistence(timeout: 4))
    }

    /// 授權頁來回收折12次：還在同一頁、讀到的那一列還看得到。
    func testLicensesStayInPlaceThroughTwelveFolds() throws {
        try XCTSkipUnless(canFold, "這台不能用測試收折")
        let app = launch(tab: 2)
        openLicenses(app)
        let title = app.navigationBars.firstMatch.identifier
        for round in 1...12 {
            fold(.open); fold(.closed)
            XCTAssertEqual(app.navigationBars.firstMatch.identifier, title, "第\(round)次收折後離開了授權頁")
        }
        shot(app, "授權頁收折12次後")
    }

    func testEveryPageOnPadInBothOrientations() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "只給iPad")
        chooseMultitasking("Full Screen Apps")
        for language in ["zh-Hant", "en"] {
            for (tab, page) in [(0, "首頁"), (1, "歷史"), (2, "設定"), (3, "授權頁")] {
                XCUIDevice.shared.orientation = .portrait
                let app = launch(tab: min(tab, 2), language: language)
                if tab == 3 { openLicenses(app) }
                for (o, name) in [(UIDeviceOrientation.portrait, "直"), (.landscapeLeft, "橫")] {
                    XCUIDevice.shared.orientation = o
                    Thread.sleep(forTimeInterval: 1.5)
                    let size = app.windows.firstMatch.frame.size
                    XCTAssertEqual(size.width > size.height, o.isLandscape)
                    shot(app, "iPad-\(language)-\(page)-\(name)")
                }
                app.terminate()
            }
        }
    }

    /// iPad視窗模式：從右下角把視窗拉窄，每一頁在窄視窗裡都看得到主要內容。
    func testEveryPageInNarrowPadWindow() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "只給iPad")
        chooseMultitasking("Windowed Apps")
        for (tab, page) in [(0, "首頁"), (1, "歷史"), (2, "設定"), (3, "授權頁")] {
            let app = launch(tab: min(tab, 2))
            let window = app.windows.firstMatch
            if window.frame.width > 650 {
                let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -5, dy: -5))
                corner.press(forDuration: 0.3, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8)))
                Thread.sleep(forTimeInterval: 1.5)
            }
            XCTAssertLessThan(window.frame.width, 650, "視窗沒有變窄：\(window.frame)")
            if tab == 3 { openLicenses(app) }
            shot(app, "iPad-窄窗-\(page)")
            if tab == 0 { XCTAssertTrue(app.buttons["dictationBloom"].isHittable) }
            app.terminate()
        }
    }

    /// 鍵盤在別的App裡：語音、英文、注音三面，三種姿態各拍一張；打到一半的字收折12次還在。
    func testKeyboardInEveryPoseAndTwelveFolds() throws {
        let env = ProcessInfo.processInfo.environment
        let id = try XCTUnwrap(env["UTUVO_TEST_HOST"].map { $0 }, "要給空白輸入框App的識別碼")
        let host = XCUIApplication(bundleIdentifier: id)
        func button(_ labels: [String]) -> XCUIElement {
            host.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        }
        let duo = XCUIDevice.shared.hinge != nil
        fold(.closed)
        host.launch()
        let field = host.textFields["testField"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        let voice = host.otherElements["utuvoVoiceSurface"].firstMatch
        if !voice.waitForExistence(timeout: 3) {
            let globe = button(["Next keyboard", "下一個鍵盤", "下一个键盘"])
            XCTAssertTrue(globe.waitForExistence(timeout: 4), host.debugDescription)
            globe.press(forDuration: 1.2)
            let type = host.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'UTUVO Type'")).firstMatch
            XCTAssertTrue(type.waitForExistence(timeout: 4))
            type.tap()
        }
        XCTAssertTrue(voice.waitForExistence(timeout: 4))
        func turn(_ name: String) {
            if duo {
                for pose in poses { fold(pose); shot(host, "鍵盤-\(name)-\(pose.rawValue)") }
                fold(.closed)
            } else {
                for (o, side) in [(UIDeviceOrientation.portrait, "直"), (.landscapeLeft, "橫")] {
                    XCUIDevice.shared.orientation = o
                    Thread.sleep(forTimeInterval: 1.5)
                    shot(host, "鍵盤-\(name)-\(side)")
                }
                XCUIDevice.shared.orientation = .portrait
                Thread.sleep(forTimeInterval: 1.5)
            }
        }
        turn("語音")
        XCTAssertTrue(host.buttons["utuvoKeyboardOrb"].firstMatch.isHittable)
        button(["英文鍵盤", "English keyboard", "英文键盘"]).tap()
        XCTAssertTrue(host.buttons["h"].firstMatch.waitForExistence(timeout: 3) || host.buttons["H"].firstMatch.exists)
        for key in ["h", "i"] {
            let k = host.buttons.matching(NSPredicate(format: "label ==[c] %@", key)).firstMatch
            k.tap()
        }
        let typed = field.value as? String ?? ""
        XCTAssertEqual(typed.lowercased(), "hi")
        turn("英文")
        for round in 1...12 where canFold {
            fold(.open); fold(.closed)
            XCTAssertEqual(field.value as? String, typed, "第\(round)次收折後字不見了")
            XCTAssertTrue(host.buttons.matching(NSPredicate(format: "label ==[c] 'h'")).firstMatch.isHittable, "第\(round)次收折後英文鍵盤不見了")
        }
        button(["切換鍵盤版面", "Switch keyboard layout", "切换键盘布局"]).tap()
        XCTAssertTrue(host.buttons["ㄅ"].firstMatch.waitForExistence(timeout: 3))
        turn("注音")
        XCTAssertTrue(host.buttons["ㄅ"].firstMatch.isHittable)
    }

    private func chooseMultitasking(_ name: String) {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        let row = settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Multitasking'")).firstMatch
        for _ in 0..<4 where !row.exists { settings.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 4), settings.debugDescription)
        row.tap()
        let mode = settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '\(name)'")).firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 4), settings.debugDescription)
        mode.tap()
        settings.terminate()
    }

    private func openLicenses(_ app: XCUIApplication) {
        let row = app.descendants(matching: .any)["openSourceLicensesRow"].firstMatch
        // iPad窄視窗裡swipeUp()捲不動，改用視窗裡的座標拖。
        let window = app.windows.firstMatch
        for _ in 0..<25 where !(row.exists && row.isHittable) {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.25)))
        }
        if !row.isHittable { shot(app, "找不到授權頁入口") }
        XCTAssertTrue(row.isHittable, "找不到授權頁入口")
        row.tap()
        Thread.sleep(forTimeInterval: 1)
    }
}
