import StoreKitTest
import XCTest

/// App Store 截圖（6.9 吋）：`TEST_RUNNER_UTUVO_STORE_SHOTS=1` 才跑，截圖存成 xcresult 附件。
/// 模擬器沒麥克風：錄音姿態走 DEBUG launch arg，歷史用 `-utuvo.type.ios.seedHistory` 種範例。
/// 简中版：`TEST_RUNNER_UTUVO_SHOT_LOCALE=zh-Hans`（主 app 用 launch args 切；鍵盤跟系統語言走，要在系統已是简中的模擬器跑）。
/// `TEST_RUNNER_UTUVO_SHOT_DIR` 有設就另存 PNG 到主機資料夾。
@MainActor
final class AppStoreScreenshotTests: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UTUVO_STORE_SHOTS"] == "1", "只在出截圖時跑")
        continueAfterFailure = false
    }

    /// `en`、`zh-Hans`，沒設就是繁中。
    private var locale: String { ProcessInfo.processInfo.environment["UTUVO_SHOT_LOCALE"] ?? "zh-Hant" }
    private func text(_ hant: String, _ hans: String, _ en: String) -> String {
        locale == "en" ? en : locale == "zh-Hans" ? hans : hant
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        if let dir = ProcessInfo.processInfo.environment["UTUVO_SHOT_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func launchApp(_ args: [String]) -> XCUIApplication {
        // 先回主畫面：從別的 app 切過來狀態列會留「◀︎ 上一個 app」。
        XCUIDevice.shared.press(.home)
        let app = XCUIApplication()
        app.terminate()
        let dictation = text("zh-TW", "zh-CN", "en-US")
        app.launchArguments = ["-utuvo.type.ios.seedHistory", "YES", "-utuvo.type.ios.seedReplace", "YES",
                               "-utuvo.type.ios.seedUsage", "YES", "-utuvo.type.ios.keyboardGuideDismissed", "YES"] + args
            + ["-AppleLanguages", "(\(locale))", "-AppleLocale", text("zh_TW", "zh_CN", "en_US"),
               "-utuvo.type.keyboard.language", dictation, "-utuvo.type.ios.language", dictation]
        app.launch()
        return app
    }

    func test1Home() {
        _ = launchApp([])
        sleep(3)
        shot("01-home")
    }

    func test2Listening() {
        _ = launchApp(["-utuvo.type.ios.orbDemo", "YES",
                       "-utuvo.type.ios.previewOutput", text("明天下午三點在錄音室對 Atmos 母帶，記得帶硬碟和耳機。",
                                                                 "明天下午三点在录音室对 Atmos 母带，记得带硬盘和耳机。",
                                                                 "Atmos master check tomorrow at three. Please bring the drive and your headphones.")])
        sleep(2)
        shot("02-listening")
    }

    func test3History() {
        let app = launchApp([])
        // iPad 的分頁列在上方，不一定是 tabBars；用標籤找按鈕兩邊都通。
        app.buttons.matching(NSPredicate(format: "label == %@", text("歷史", "历史", "History"))).firstMatch.tap()
        sleep(2)
        shot("05-history")
    }

    /// 走正規路徑在「設定」加入 UTUVO Type 鍵盤（defaults 寫入只對自家 app 有效，系統 app 的清單看不到）。
    func test0EnableKeyboard() {
        // 剛裝好、還沒開過的 app，系統設定的鍵盤清單看不到它：先開一次。
        let app = launchApp([])
        sleep(2)
        app.terminate()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        for label in ["General", "Keyboard"] {
            let cell = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 5), "找不到 \(label)：\n\(settings.debugDescription)")
            cell.tap()
        }
        let list = settings.cells["KEYBOARDS"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        list.tap()
        sleep(1)
        print("KEYBOARD LIST:", settings.cells.allElementsBoundByIndex.map(\.label))
        if settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'UTUVO Type'")).firstMatch.waitForExistence(timeout: 2) {
            print("KEYBOARD ALREADY LISTED"); return
        }
        let add = settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "\(settings.debugDescription)")
        add.tap()
        let ours = settings.descendants(matching: .any).matching(NSPredicate(format: "label == 'UTUVO Type'")).firstMatch
        XCTAssertTrue(ours.waitForExistence(timeout: 5), "新增鍵盤清單沒有 UTUVO Type：\n\(settings.debugDescription)")
        ours.tap()
        sleep(1)
        print("KEYBOARD ADDED")
    }

    func test4KeyboardInMessages() throws {
        for (pose, name) in [("recording", "03-keyboard-recording"), ("arc", "04-keyboard-translate")] {
            let app = launchApp(["-utuvo.type.keyboard.debugPose", pose])
            sleep(1)
            app.terminate()
            let messages = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
            messages.launch()
            for label in ["Continue", "Not Now", "OK", "继续", "以后", "好"] where messages.buttons[label].waitForExistence(timeout: 1) {
                messages.buttons[label].tap()
            }
            // 模擬器內建幾段範例對話：點第一段進去，在對話裡叫鍵盤（比空白的新訊息像真實使用）。
            let thread = messages.cells.firstMatch
            if thread.waitForExistence(timeout: 4) { thread.tap() }
            let body = messages.textFields["messageBodyField"]
            XCTAssertTrue(body.waitForExistence(timeout: 5), "找不到訊息輸入框：\n\(messages.debugDescription)")
            body.tap()
            // 第二次打開系統鍵盤時，iOS 會跳「滑動輸入」的介紹蓋住鍵盤，按掉才看得到地球鍵。
            let tip = messages.descendants(matching: .any).matching(NSPredicate(format: "label IN {'Continue', '繼續', '继续'}")).firstMatch
            if tip.waitForExistence(timeout: 2) { tip.tap(); sleep(1) }
            // 長按地球鍵，從清單直接選 UTUVO Type（輪流切會停在哪個鍵盤不確定）。
            // 已經是我們的鍵盤就不用切（系統會記住上一次用的鍵盤）。
            // 語言徽章只有 UTUVO Type 鍵盤有（「繁中」或「简中」，看上次選的聽寫語言）。
            let badge = messages.buttons.matching(NSPredicate(format: "label IN {'繁中', '简中', 'EN'}")).firstMatch
            if !badge.waitForExistence(timeout: 2) {
                // 地球鍵標籤跟系統語言走（简中系統叫「下一个键盘」）。
                let globe = messages.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', '下一个键盘', '下一個鍵盤'}")).firstMatch
                XCTAssertTrue(globe.waitForExistence(timeout: 5), "找不到地球鍵：\n\(messages.debugDescription)")
                globe.press(forDuration: 1.2)
                let pick = messages.descendants(matching: .any).matching(NSPredicate(format: "label == 'UTUVO Type'")).firstMatch
                XCTAssertTrue(pick.waitForExistence(timeout: 4), "鍵盤清單沒有 UTUVO Type：\n\(messages.debugDescription)")
                pick.tap()
            }
            // 斷言真的是我們的鍵盤：語言徽章「繁中」只有 UTUVO Type 鍵盤有。
            // Messages 裡鍵盤的無障礙樹有時接不上（畫面在、元素找不到；模擬器測試工具的毛病）。
            // 這是出截圖用的測試：找不到就照拍，並在 log 標記要目視確認，不擋出圖。
            if !badge.waitForExistence(timeout: 5) { print("⚠️ \(name)：AX 樹找不到語言徽章，截圖要目視確認是 UTUVO Type 鍵盤") }
            sleep(2)
            shot(name)
            messages.terminate()
        }
    }
}

/// 教學影片分場（2026-09-26，照「還能花」做法）：`TEST_RUNNER_UTUVO_TOUR=<scene>` 才跑，一場一次，
/// 外面用 `simctl io recordVideo` 錄。模擬器要是繁中系統語言（設定、訊息的標籤都是中文）。
/// 結束時印 `TOUR-DONE <scene>`，錄影腳本看到它才收。
@MainActor
final class TutorialTourUITests: XCTestCase {
    private var scene: String { ProcessInfo.processInfo.environment["UTUVO_TOUR"] ?? "" }

    override func setUp() async throws {
        try XCTSkipIf(scene.isEmpty, "只在錄教學影片時跑")
        continueAfterFailure = false
    }

    private func any(_ app: XCUIApplication, _ format: String, _ args: CVarArg...) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: args)).firstMatch
    }

    private func tapWhenReady(_ element: XCUIElement, _ what: String, in app: XCUIApplication, timeout: TimeInterval = 8) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "找不到 \(what)：\n\(app.debugDescription)")
        element.tap()
    }

    private func launchApp(_ args: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-utuvo.type.ios.keyboardGuideDismissed", "YES", "-utuvo.type.keyboard.language", "zh-TW",
                               "-utuvo.type.ios.language", "zh-TW"] + args
        app.launch()
        return app
    }

    private func shotToDir(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["UTUVO_SHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func openSettingsTab(_ app: XCUIApplication) {
        tapWhenReady(app.tabBars.buttons["設定"], "設定 tab", in: app)
        sleep(1)
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 10) {
        for _ in 0..<maxSwipes where !(element.exists && element.isHittable) {
            app.swipeUp(velocity: .slow)
            usleep(600_000)
        }
    }

    /// 訊息 App 的輸入框，並切到 UTUVO Type 鍵盤。
    private func messagesWithOurKeyboard() -> XCUIApplication {
        let messages = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
        messages.launch()
        for label in ["繼續", "以後", "好", "Continue", "Not Now", "OK"] where messages.buttons[label].waitForExistence(timeout: 1) {
            messages.buttons[label].tap()
        }
        let thread = messages.cells.firstMatch
        if thread.waitForExistence(timeout: 4) { thread.tap() }
        let body = messages.textFields["messageBodyField"]
        tapWhenReady(body, "訊息輸入框", in: messages)
        return messages
    }

    private func pickOurKeyboard(_ messages: XCUIApplication) {
        let badge = messages.buttons.matching(NSPredicate(format: "label IN {'繁中', '简中'}")).firstMatch
        if badge.waitForExistence(timeout: 2) { return }
        let globe = messages.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', '下一個鍵盤', '下一个键盘'}")).firstMatch
        XCTAssertTrue(globe.waitForExistence(timeout: 5), "找不到地球鍵：\n\(messages.debugDescription)")
        sleep(1)
        globe.press(forDuration: 1.4)
        sleep(1)
        tapWhenReady(any(messages, "label == 'UTUVO Type'"), "鍵盤清單的 UTUVO Type", in: messages)
    }

    func testTour() throws {
        switch scene {
        case "home":
            _ = launchApp(["-utuvo.type.ios.orbDemo", "YES",
                           "-utuvo.type.ios.previewOutput", "明天下午三點在錄音室對 Atmos 母帶，記得帶硬碟和耳機。"])
            sleep(7)

        case "addkb":
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            settings.terminate()
            settings.launch()
            sleep(2)
            let general = any(settings, "label == '一般'")
            scrollTo(general, in: settings)
            tapWhenReady(general, "一般", in: settings)
            sleep(1)
            let keyboard = any(settings, "label == '鍵盤'")
            scrollTo(keyboard, in: settings)
            tapWhenReady(keyboard, "鍵盤", in: settings)
            sleep(1)
            tapWhenReady(settings.cells.matching(NSPredicate(format: "label BEGINSWITH '鍵盤'")).firstMatch, "鍵盤清單", in: settings)
            sleep(1)
            tapWhenReady(any(settings, "identifier == 'AddNewKeyboard' OR label BEGINSWITH '新增鍵盤' OR label BEGINSWITH '加入新鍵盤'"), "新增鍵盤", in: settings)
            sleep(1)
            let ours = any(settings, "label == 'UTUVO Type'")
            scrollTo(ours, in: settings)
            tapWhenReady(ours, "UTUVO Type", in: settings)
            sleep(2)

        case "fullaccess":
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            settings.activate()
            sleep(1)
            let toggle = settings.switches.firstMatch
            if !toggle.waitForExistence(timeout: 2) {
                tapWhenReady(any(settings, "label BEGINSWITH 'UTUVO Type'"), "鍵盤清單裡的 UTUVO Type", in: settings)
                sleep(1)
            }
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), "找不到允許完整取用開關：\n\(settings.debugDescription)")
            sleep(1)
            // iOS 26+ 的開關要點在開關本體（右側），點整列不會切。
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            let allow = settings.alerts.buttons.matching(NSPredicate(format: "label IN {'允許', 'Allow'}")).firstMatch
            if allow.waitForExistence(timeout: 4) { sleep(1); allow.tap() }
            sleep(1)
            XCTAssertEqual(toggle.value as? String, "1", "允許完整取用沒有打開：\n\(settings.debugDescription)")
            sleep(1)

        case "switchkb":
            let messages = messagesWithOurKeyboard()
            sleep(2)
            // 前面幾場已經切到 UTUVO Type：先點一下地球換回系統鍵盤，才拍得到「長按地球選鍵盤」。
            let globe = messages.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', '下一個鍵盤', '下一个键盘'}")).firstMatch
            let badge = messages.buttons.matching(NSPredicate(format: "label IN {'繁中', '简中'}")).firstMatch
            // 系統第一次切鍵盤會跳「Quickly Change Keyboards」說明，按 Continue 收掉（影片剪掉這段）。
            func dismissKeyboardTip() {
                let cont = messages.buttons.matching(NSPredicate(format: "label IN {'Continue', '繼續', '继续'}")).firstMatch
                if cont.waitForExistence(timeout: 2) { cont.tap(); sleep(1) }
            }
            if badge.exists, globe.exists { globe.tap(); sleep(2); dismissKeyboardTip() }
            dismissKeyboardTip()
            for attempt in 0..<3 {
                XCTAssertTrue(globe.waitForExistence(timeout: 5), "找不到地球鍵")
                globe.press(forDuration: 1.6)
                sleep(1)
                let ours = any(messages, "label == 'UTUVO Type'")
                if ours.waitForExistence(timeout: 3) { sleep(1); ours.tap(); break }
                // 長按被說明頁或輸入框的選單吃掉：收掉再試
                dismissKeyboardTip()
                messages.textFields["messageBodyField"].tap()
                sleep(1)
                XCTAssertLessThan(attempt, 2, "長按地球三次都沒出現鍵盤清單")
            }
            XCTAssertTrue(badge.waitForExistence(timeout: 6), "沒切到 UTUVO Type")
            sleep(3)

        case "jump":
            // 鍵盤第一次點光球：跳到 UTUVO Type 開麥克風（URL 跟鍵盤送的一樣，帶回訊息的 bundle id）。
            let messages = messagesWithOurKeyboard()
            pickOurKeyboard(messages)
            sleep(2)
            XCUIDevice.shared.system.open(URL(string: "utuvotype://voice?lang=zh-TW&return=com.apple.MobileSMS")!)
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for label in ["打開", "Open"] where springboard.buttons[label].waitForExistence(timeout: 2) { springboard.buttons[label].tap() }
            let app = XCUIApplication()
            _ = app.wait(for: .runningForeground, timeout: 8)
            // 第一次會問麥克風／語音辨識權限：照實按「允許」（這也是教學的一步）。
            for _ in 0..<3 {
                let allow = springboard.buttons.matching(NSPredicate(format: "label IN {'允許', '好', 'Allow', 'OK'}")).firstMatch
                if allow.waitForExistence(timeout: 3) { sleep(1); allow.tap() } else { break }
            }
            sleep(5)
            let end = app.buttons["結束鍵盤語音"]
            if end.waitForExistence(timeout: 3) { end.tap() }
            sleep(1)

        case "speak":
            let app = launchApp(["-utuvo.type.keyboard.debugPose", "flow:4"])
            sleep(1)
            app.terminate()
            let messages = messagesWithOurKeyboard()
            pickOurKeyboard(messages)
            sleep(7)
            messages.terminate()
            // 收掉姿態，免得之後的場景又自動演一次。
            let clean = launchApp()
            sleep(1)
            clean.terminate()

        case "keepopen":
            let app = launchApp()
            openSettingsTab(app)
            let picker = any(app, "label BEGINSWITH '鍵盤語音保持開啟'")
            scrollTo(picker, in: app)
            sleep(1)
            picker.tap()
            sleep(1)
            let thirty = any(app, "label == '30 分鐘'")
            if thirty.waitForExistence(timeout: 3) { thirty.tap() }
            sleep(2)

        case "groqapp":
            let app = launchApp()
            openSettingsTab(app)
            let row = app.descendants(matching: .any)["smartCleanupRow"]
            scrollTo(row, in: app)
            sleep(1)
            row.tap()
            sleep(2)
            let picker = app.buttons.containing(NSPredicate(format: "label CONTAINS '服務'")).firstMatch
            if picker.waitForExistence(timeout: 3) {
                picker.tap(); sleep(1)
                any(app, "label == 'Groq（推薦）'").tap(); sleep(1)
            }
            let field = app.secureTextFields["smartKey"]
            scrollTo(field, in: app)
            field.tap()
            field.typeText("gsk_demo_placeholder_0000")
            sleep(1)
            app.buttons["儲存"].firstMatch.tap()
            sleep(1)
            let toggle = app.switches["用這把 key 辨識語音"]
            scrollTo(toggle, in: app)
            sleep(1)
            if toggle.exists { toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap() }
            sleep(2)

        case "dict":
            let app = launchApp()
            openSettingsTab(app)
            let field = app.textFields["dictionaryTerm"]
            scrollTo(field, in: app)
            sleep(1)
            field.tap()
            field.typeText("Tonmeister")
            sleep(1)
            app.buttons["加入"].firstMatch.tap()
            sleep(2)

        // ── v3 影片（10-15）：App 內一步一步教學 → 真設定路徑 → 模式面板 → Groq key ──
        case "guide":
            let app = launchApp()
            openSettingsTab(app)
            let guide = any(app, "label BEGINSWITH '使用教學'")
            scrollTo(guide, in: app)
            sleep(1)
            guide.tap()
            XCTAssertTrue(app.buttons["tutorial-keyboard"].waitForExistence(timeout: 5))
            sleep(4)
            app.buttons["tutorial-keyboard"].tap()
            sleep(3)
            for _ in 0..<5 { app.buttons["tutorialNext"].tap(); sleep(2) }
            sleep(1)

        case "settingspath":
            // 教學第 1 頁按「打開設定」→ 設定首頁 → App → UTUVO Type → 鍵盤 → 兩個開關＋允許。
            let app = launchApp()
            openSettingsTab(app)
            let guide = any(app, "label BEGINSWITH '使用教學'")
            scrollTo(guide, in: app)
            guide.tap()
            tapWhenReady(app.buttons["tutorial-keyboard"], "加入鍵盤教學", in: app)
            sleep(2)
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            settings.terminate()
            tapWhenReady(app.buttons["tutorialOpenSettings"], "打開設定", in: app)
            _ = settings.wait(for: .runningForeground, timeout: 10)
            sleep(2)
            let keyboards = settings.staticTexts["鍵盤"].firstMatch
            if !keyboards.waitForExistence(timeout: 2) {
                let apps = settings.staticTexts["App"].firstMatch
                scrollTo(apps, in: settings)
                sleep(1)
                tapWhenReady(apps, "App", in: settings)
                sleep(2)
                let ours = settings.staticTexts["UTUVO Type"].firstMatch
                scrollTo(ours, in: settings, maxSwipes: 14)
                sleep(1)
                tapWhenReady(ours, "UTUVO Type", in: settings)
                sleep(2)
            }
            tapWhenReady(keyboards, "鍵盤", in: settings)
            sleep(2)
            let kb = settings.switches["UTUVO Type"]
            XCTAssertTrue(kb.waitForExistence(timeout: 5))
            if kb.value as? String != "1" { kb.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
            sleep(2)
            let full = settings.switches["允許完整取用"]
            XCTAssertTrue(full.waitForExistence(timeout: 5))
            if full.value as? String != "1" {
                full.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
                let allow = settings.alerts.buttons.matching(NSPredicate(format: "label IN {'允許', 'Allow'}")).firstMatch
                if allow.waitForExistence(timeout: 4) { sleep(2); allow.tap() }
            }
            sleep(2)
            XCTAssertEqual(full.value as? String, "1", "允許完整取用沒有打開")

        case "modes":
            let messages = messagesWithOurKeyboard()
            pickOurKeyboard(messages)
            sleep(2)
            tapWhenReady(messages.buttons["utuvoKeyboardModeChip"], "模式鈕", in: messages)
            sleep(4)
            tapWhenReady(messages.buttons["utuvoKeyboardMode-helpWrite"], "幫我寫", in: messages)
            sleep(4)

        case "guidegroq":
            let app = launchApp()
            openSettingsTab(app)
            let guide = any(app, "label BEGINSWITH '使用教學'")
            scrollTo(guide, in: app)
            guide.tap()
            tapWhenReady(app.buttons["tutorial-groqKey"], "Groq 教學", in: app)
            sleep(3)
            // 每按一次都等「第 n 步」真的換頁（連按太快會被翻頁動畫吃掉一頁）。
            for n in 2...6 {
                app.buttons["tutorialNext"].tap()
                let progress = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "第 \(n) 步")).firstMatch
                XCTAssertTrue(progress.waitForExistence(timeout: 4), "沒有翻到第 \(n) 步")
                sleep(3)
            }

        case "groqpaste":
            let app = launchApp()
            openSettingsTab(app)
            let guide = any(app, "label BEGINSWITH '使用教學'")
            scrollTo(guide, in: app)
            guide.tap()
            tapWhenReady(app.buttons["tutorial-groqKey"], "Groq 教學", in: app)
            for _ in 0..<6 { app.buttons["tutorialNext"].tap(); usleep(400_000) }
            sleep(2)
            if let key = ProcessInfo.processInfo.environment["UTUVO_GROQ_TEST_KEY"] { UIPasteboard.general.string = key }
            tapWhenReady(app.buttons["tutorialPasteKey"], "貼上", in: app)
            XCTAssertTrue(app.staticTexts["存好了，也測試過可以用！"].waitForExistence(timeout: 20), "貼上沒有存好")
            UIPasteboard.general.string = ""
            sleep(4)

        case "tipjar":
            // 幫我加油（0.2.4）：本機 StoreKit 設定，真的走一次購買；兩張截圖（清單＋謝謝）也是 IAP 送審截圖。
            let session = try SKTestSession(configurationFileNamed: "TypeTips")
            session.disableDialogs = true
            session.failTransactionsEnabled = false
            session.askToBuyEnabled = false
            session.clearTransactions()
            let app = launchApp()
            openSettingsTab(app)
            let row = app.descendants(matching: .any)["tipJarRow"]
            scrollTo(row, in: app)
            sleep(1)
            row.tap()
            let coffee = app.buttons["tip:com.utuvo.type.ios.tip.coffee"]
            XCTAssertTrue(coffee.waitForExistence(timeout: 10), "加油清單沒載出來：\n\(app.debugDescription)")
            XCTAssertTrue(app.buttons["tip:com.utuvo.type.ios.tip.boost"].exists)
            sleep(1)
            shotToDir("tipjar-list")
            coffee.tap()
            let thanks = app.alerts["謝謝你的加油！"]
            XCTAssertTrue(thanks.waitForExistence(timeout: 10), "買完沒有出現謝謝：\n\(app.debugDescription)")
            sleep(1)
            shotToDir("tipjar-thanks")
            thanks.buttons.firstMatch.tap()
            XCTAssertEqual(session.allTransactions().count, 1, "應該剛好一筆交易")
            session.clearTransactions()
            sleep(1)

        default:
            XCTFail("不認得的場景 \(scene)")
        }
        print("TOUR-DONE \(scene)")
    }
}

/// iPad 版面截圖（2026-11-12 iPad 版）：`TEST_RUNNER_UTUVO_IPAD_SHOTS=1` 才跑，在 iPad 模擬器上
/// 直向／橫向各截聽寫（空白＋有輸出）、歷史、設定。`TEST_RUNNER_UTUVO_SHOT_DIR` 有設就另存 PNG。
/// 也是之後送審補 13 吋 iPad 截圖的來源。
@MainActor
final class IPadLayoutShots: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UTUVO_IPAD_SHOTS"] == "1", "只在出 iPad 截圖時跑")
        // `TEST_RUNNER_UTUVO_SHOTS_ANY_DEVICE=1`：在 iPhone 上跑同一套（回歸比對 iPhone 沒被 iPad 改動影響）。
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad
                          || ProcessInfo.processInfo.environment["UTUVO_SHOTS_ANY_DEVICE"] == "1", "要在 iPad 模擬器上跑")
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        if let dir = ProcessInfo.processInfo.environment["UTUVO_SHOT_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-utuvo.type.ios.seedHistory", "YES", "-utuvo.type.ios.seedUsage", "YES",
                               "-utuvo.type.keyboard.language", "zh-TW", "-utuvo.type.ios.language", "zh-TW"] + extra
        app.launch()
        sleep(3)
        return app
    }

    private func tab(_ app: XCUIApplication, _ label: String) {
        let button = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), "找不到分頁 \(label)：\n\(app.debugDescription)")
        button.tap()
        sleep(2)
    }

    func testLayouts() {
        let extraArgs = ProcessInfo.processInfo.environment["UTUVO_SHOT_ARGS"]?.split(separator: " ").map(String.init) ?? []
        let prefix = ProcessInfo.processInfo.environment["UTUVO_SHOT_PREFIX"] ?? "ipad"
        for (orientation, tag) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            sleep(1)
            var app = launch(["-utuvo.type.ios.keyboardGuideDismissed", "NO"] + extraArgs)
            shot("\(prefix)-\(tag)-1-home")
            tab(app, "歷史")
            shot("\(prefix)-\(tag)-3-history")
            tab(app, "設定")
            shot("\(prefix)-\(tag)-4-settings")
            app = launch(["-utuvo.type.ios.keyboardGuideDismissed", "YES", "-utuvo.type.ios.orbDemo", "YES",
                          "-utuvo.type.ios.previewOutput", "明天下午三點在錄音室對 Atmos 母帶，記得帶硬碟和耳機。"] + extraArgs)
            shot("\(prefix)-\(tag)-2-output")
        }
    }

    /// iPad 上的 UTUVO Type 鍵盤：在 App 自己的搜尋框叫鍵盤，直向／橫向各截語音模式與打字模式。
    func testKeyboard() {
        enableKeyboard()
        for (orientation, tag) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            sleep(1)
            let app = launch(["-utuvo.type.ios.keyboardGuideDismissed", "YES"])
            tab(app, "歷史")
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "找不到搜尋框：\n\(app.debugDescription)")
            field.tap()
            sleep(1)
            let orb = app.descendants(matching: .any)["utuvoKeyboardOrb"]
            if !orb.waitForExistence(timeout: 3) {
                let globe = app.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', '下一個鍵盤', '下一个键盘'}")).firstMatch
                XCTAssertTrue(globe.waitForExistence(timeout: 5), "找不到地球鍵：\n\(app.debugDescription)")
                globe.press(forDuration: 1.2)
                let pick = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'UTUVO Type'")).firstMatch
                XCTAssertTrue(pick.waitForExistence(timeout: 4), "鍵盤清單沒有 UTUVO Type：\n\(app.debugDescription)")
                pick.tap()
            }
            if !orb.waitForExistence(timeout: 5) { print("⚠️ AX 樹找不到光球，截圖要目視確認") }
            sleep(2)
            shot("kb-\(tag)-1-voice")
            // 左側「EN」→ 英文打字；再按右上版面鍵 → 注音。標籤跟系統語言走（模擬器多半是英文）。
            let english = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label IN {'英文鍵盤', 'English keyboard', 'English Keyboard'}")).firstMatch
            guard english.waitForExistence(timeout: 3) else {
                XCTFail("找不到 EN 鍵：\n\(app.debugDescription)"); app.terminate(); continue
            }
            english.tap()
            sleep(2)
            shot("kb-\(tag)-2-english")
            let layoutKey = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label IN {'切換鍵盤版面', 'Switch keyboard layout', 'Switch Keyboard Layout'}")).firstMatch
            if layoutKey.waitForExistence(timeout: 3) {
                layoutKey.tap()
                sleep(2)
                shot("kb-\(tag)-3-zhuyin")
            } else {
                print("⚠️ 找不到切換鍵盤版面鍵：\n\(app.debugDescription)")
            }
            app.terminate()
        }
    }

    /// 11-18：iPad 鍵盤「收起鍵盤」鍵——語音面右欄、打字面底排最右各一顆，按了鍵盤要收掉。
    /// 在 iPhone 跑（`UTUVO_SHOTS_ANY_DEVICE=1`）則反過來：兩面都不該有這顆。
    func testDismissKey() {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        enableKeyboard()
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        let app = launch(["-utuvo.type.ios.keyboardGuideDismissed", "YES"])
        tab(app, "歷史")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "找不到搜尋框：\n\(app.debugDescription)")
        let orb = app.descendants(matching: .any)["utuvoKeyboardOrb"]
        let dismiss = app.descendants(matching: .any)["utuvoDismissKey"]
        func openUTUVO() {
            field.tap()
            sleep(1)
            // 收起過一次後 iPadOS（模擬器）會記住「縮小」狀態，只剩右下角一顆「鍵盤」小鈕：點它→「顯示鍵盤」叫回來。
            let restore = app.buttons.matching(NSPredicate(format: "identifier IN {'鍵盤', '键盘', 'Keyboard'}")).firstMatch
            if !orb.waitForExistence(timeout: 4), restore.exists {
                restore.tap()  // 系統選單：鍵盤設定／顯示鍵盤／表情符號／各輸入法
                let show = app.descendants(matching: .any).matching(NSPredicate(format: "label IN {'顯示鍵盤', '显示键盘', 'Show Keyboard'}")).firstMatch
                if show.waitForExistence(timeout: 3) { show.tap(); sleep(2) }
                // 叫回來的鍵盤無障礙樹常接不上（模擬器毛病）：收掉焦點再點一次搜尋框。
                if !orb.waitForExistence(timeout: 3) {
                    shot("dbg-after-show")
                    app.buttons["OverflowBarButtonItem"].firstMatch.tap(); sleep(1)
                    app.tap(); sleep(1)
                    field.tap(); sleep(2)
                }
            }
            // 第一次叫鍵盤（冷啟動 extension）有時要好幾秒，先多等一下再改用地球鍵挑。
            if !orb.waitForExistence(timeout: 8) {
                let globe = app.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', '下一個鍵盤', '下一个键盘'}")).firstMatch
                XCTAssertTrue(globe.waitForExistence(timeout: 5), "找不到地球鍵：\n\(app.debugDescription)")
                globe.press(forDuration: 1.2)
                let pick = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'UTUVO Type'")).firstMatch
                XCTAssertTrue(pick.waitForExistence(timeout: 4), "鍵盤清單沒有 UTUVO Type：\n\(app.debugDescription)")
                pick.tap()
            }
            XCTAssertTrue(orb.waitForExistence(timeout: 5), "UTUVO 鍵盤沒出來：\n\(app.debugDescription)")
            sleep(1)
        }
        let gone = NSPredicate(format: "exists == false")
        // 語音面
        openUTUVO()
        guard pad else {
            XCTAssertFalse(dismiss.exists, "iPhone 語音面不該有收起鍵盤鍵")
            let english = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label IN {'英文鍵盤', 'English keyboard', 'English Keyboard'}")).firstMatch
            if english.waitForExistence(timeout: 3) { english.tap(); sleep(2) }
            XCTAssertFalse(dismiss.exists, "iPhone 打字面不該有收起鍵盤鍵")
            app.terminate(); return
        }
        XCTAssertTrue(dismiss.waitForExistence(timeout: 3), "語音面找不到收起鍵盤鍵：\n\(app.debugDescription)")
        XCTAssertTrue(["收起鍵盤", "Hide keyboard", "收起键盘"].contains(dismiss.label), "標籤不對：\(dismiss.label)")
        shot("dismiss-1-voice")
        dismiss.tap()
        expectation(for: gone, evaluatedWith: orb)
        waitForExpectations(timeout: 5)
        shot("dismiss-2-voice-gone")
        // 打字面
        openUTUVO()
        let english = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN {'英文鍵盤', 'English keyboard', 'English Keyboard'}")).firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 3), "找不到 EN 鍵")
        english.tap()
        sleep(2)
        XCTAssertTrue(dismiss.waitForExistence(timeout: 3), "打字面找不到收起鍵盤鍵：\n\(app.debugDescription)")
        shot("dismiss-3-typing")
        let anyKey = app.keys.matching(NSPredicate(format: "label IN {'space', '空白', '空格'}")).firstMatch
        let spaceKey = anyKey.exists ? anyKey : app.descendants(matching: .any).matching(NSPredicate(format: "label IN {'space', '空白', '空格'}")).firstMatch
        XCTAssertTrue(spaceKey.exists, "找不到空白鍵")
        dismiss.tap()
        expectation(for: gone, evaluatedWith: spaceKey)
        waitForExpectations(timeout: 5)
        shot("dismiss-4-typing-gone")
        app.terminate()
    }

    /// 直向開著「完整教學」、走到第 2 步，轉橫向後教學頁要還在、步驟不跳回去
    ///（11-12 審查：教學頁原本掛在引導卡按鈕上，轉向換版面會把它重建）。
    /// 引導卡只在鍵盤沒出現過時才有——要在沒加過 UTUVO Type 鍵盤的模擬器上跑。
    func testGuideSurvivesRotation() {
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        let app = launch(["-utuvo.type.ios.keyboardGuideDismissed", "NO"])
        let guide = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "第一次會跳到 UTUVO Type")).firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 5), "沒有引導卡（鍵盤已出現過？）：\n\(app.debugDescription)")
        guide.tap()
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'tutorial-'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5), "教學清單沒出來")
        first.tap()
        let next = app.buttons["tutorialNext"]
        XCTAssertTrue(next.waitForExistence(timeout: 5), "沒有下一步鈕")
        next.tap()
        sleep(1)
        let progress = app.descendants(matching: .any)["tutorialProgress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 3))
        let before = progress.label
        shot("guide-rotate-1-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("guide-rotate-2-landscape")
        XCTAssertTrue(progress.waitForExistence(timeout: 3), "轉向後教學頁不見了")
        XCTAssertEqual(progress.label, before, "轉向後教學步驟跳掉了")
        XCUIDevice.shared.orientation = .portrait
    }

    /// iPad 沒有震動馬達：設定頁不顯示「介面震動」、打字手感頁不顯示「按鍵震動」，按鍵聲音照留。
    /// 在 iPhone 跑（`UTUVO_SHOTS_ANY_DEVICE=1`）則反過來，兩個震動控制都要在。
    func testHapticsControlsMatchDevice() {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let app = launch([])
        tab(app, "設定")
        let ui = app.switches["uiHaptics"]
        let row = app.descendants(matching: .any)["keyFeedbackRow"]
        // 這一列在設定頁前段：先等它出現，真的不在畫面上才往上滑（一次一下，避免滑過頭）。
        if !row.waitForExistence(timeout: 4) || !row.isHittable {
            for _ in 0..<4 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "找不到打字手感那一列：\n\(app.debugDescription)")
        XCTAssertEqual(ui.exists, !pad, pad ? "iPad 不該有介面震動開關" : "iPhone 要有介面震動開關")
        shot("haptics-\(pad ? "pad" : "phone")-1-settings")
        row.tap()
        let sound = app.switches["keySound"]
        XCTAssertTrue(sound.waitForExistence(timeout: 5), "按鍵聲音開關不見了")
        XCTAssertEqual(app.descendants(matching: .any)["hapticStrength"].exists, !pad, pad ? "iPad 不該有按鍵震動" : "iPhone 要有按鍵震動")
        shot("haptics-\(pad ? "pad" : "phone")-2-keyfeedback")
    }

    /// 重現（11-13 使用者）：iPad「視窗化 App」模式下，在別的 App 用 UTUVO Type 鍵盤點光球，
    /// 主 App 被叫起來開麥克風之後切不回原本的 App、停在桌面。這支只記錄每一秒誰在前景＋截圖，不判對錯。
    /// `TEST_RUNNER_UTUVO_WINDOWED=1` 先到設定切成視窗化 App；`=0` 切回全螢幕。
    func testKeyboardOrbFromHostApp() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if let mode = ProcessInfo.processInfo.environment["UTUVO_WINDOWED"] {
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
            settings.launch()
            let mt = settings.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Multitasking'")).firstMatch
            XCTAssertTrue(mt.waitForExistence(timeout: 5), "找不到多工設定：\n\(settings.debugDescription)")
            mt.tap()
            sleep(1)
            let want = mode == "1" ? "Windowed Apps" : "Full Screen Apps"
            let option = settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", want)).firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5), "找不到 \(want)：\n\(settings.debugDescription)")
            option.tap()
            sleep(2)
            shot("settings-multitasking")
            for e in settings.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Apps' OR label CONTAINS[c] 'Stage' OR label CONTAINS[c] 'Window'")).allElementsBoundByIndex {
                print("MT-ELEMENT \(e.elementType.rawValue) label=\(e.label) value=\(String(describing: e.value)) selected=\(e.isSelected)")
            }
            print("MODE SET \(want)")
            settings.terminate()
        }
        let type = XCUIApplication()
        type.terminate()
        let small = ProcessInfo.processInfo.environment["UTUVO_SMALL_TYPE_WINDOW"] == "1"
        if small {
            // 桌面模式用法：先把 UTUVO Type 視窗拉小一次（右下角拖曳），之後鍵盤叫起它時會是小視窗、原本的 App 露在旁邊。
            type.launch()
            sleep(3)
            let f = type.windows.firstMatch.frame
            print("TYPE WINDOW before \(f)")
            let origin = type.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: f.maxX - 6, dy: f.maxY - 6))
                .press(forDuration: 0.6, thenDragTo: origin.withOffset(CGVector(dx: f.minX + 460, dy: f.minY + 640)))
            sleep(2)
            print("TYPE WINDOW after \(type.windows.firstMatch.frame)")
            shot("type-small-window")
            if ProcessInfo.processInfo.environment["UTUVO_TERMINATE_AFTER_SHRINK"] == "1" {
                // 系統記不記得視窗大小：關掉 App，之後由鍵盤重新叫起。
                type.terminate()
                sleep(2)
            }
        }
        let host = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
        host.launch()
        for label in ["Continue", "Not Now", "OK"] where host.buttons[label].waitForExistence(timeout: 1) { host.buttons[label].tap() }
        let thread = host.cells.firstMatch
        if thread.waitForExistence(timeout: 4) { thread.tap() }
        let body = host.textFields["messageBodyField"]
        XCTAssertTrue(body.waitForExistence(timeout: 5), "找不到訊息輸入框：\n\(host.debugDescription)")
        body.tap()
        let orb = host.descendants(matching: .any)["utuvoKeyboardOrb"]
        if !orb.waitForExistence(timeout: 3) {
            let globe = host.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', '下一個鍵盤', '下一个键盘'}")).firstMatch
            if globe.waitForExistence(timeout: 4) {
                globe.press(forDuration: 1.2)
                let pick = host.descendants(matching: .any).matching(NSPredicate(format: "label == 'UTUVO Type'")).firstMatch
                if pick.waitForExistence(timeout: 4) { pick.tap() }
            }
        }
        sleep(2)
        shot("host-0-before")
        if orb.waitForExistence(timeout: 3) {
            orb.tap()
        } else {
            // 模擬器的無障礙樹常常接不到第三方鍵盤裡的元素（畫面在、元素找不到）：
            // 用系統工具列（復原／重做那條）的位置推算光球——鍵盤從工具列下緣開始，光球中心在鍵盤頂往下 132 pt。
            let bar = host.otherElements["LeftButtonBar"]
            XCTAssertTrue(bar.waitForExistence(timeout: 3), "找不到鍵盤上方的系統工具列：\n\(host.debugDescription)")
            let window = host.windows.firstMatch.frame
            let point = CGVector(dx: window.midX, dy: bar.frame.maxY + 132)
            print("ORB BY COORDINATE \(point)")
            host.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
        }
        func state(_ a: XCUIApplication) -> String {
            switch a.state {
            case .runningForeground: return "FG"
            case .runningBackground: return "BG"
            case .runningBackgroundSuspended: return "SUSP"
            case .notRunning: return "OFF"
            default: return "?"
            }
        }
        for t in 1...10 {
            sleep(1)
            for label in ["Allow", "OK", "Open"] where springboard.buttons[label].exists { springboard.buttons[label].tap(); print("tapped \(label)") }
            // 小視窗模式下查 app.state 會讓測試程式當掉（11-13 實測兩次）：只截圖。
            if !small { print("T+\(t)s type=\(state(type)) messages=\(state(host))") }
            if (small ? [3, 5, 7] : [1, 3, 6, 10]).contains(t) { shot("host-\(t)s") }
            if small && t == 7 { return }
        }
        if small {
            // 小視窗：直接點一下露在外面的訊息視窗（右半邊）回去。
            host.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 900, dy: 300)).tap()
            sleep(2)
            shot("host-after-tap-window")
            return
        }
        // 左上角狀態列的「◀︎ 訊息」返回鈕：iPad 視窗模式下一點能不能回去。
        let crumb = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Return to' OR identifier == 'breadcrumb'")).firstMatch
        if crumb.waitForExistence(timeout: 2) {
            print("BREADCRUMB element label=\(crumb.label) frame=\(crumb.frame)")
            crumb.tap()
        } else {
            print("BREADCRUMB by coordinate")
            springboard.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 32, dy: 10)).tap()
        }
        for t in 1...3 {
            sleep(1)
            print("AFTER-CRUMB T+\(t)s type=\(state(type)) messages=\(state(host))")
        }
        shot("host-after-crumb")
        let end = type.buttons.matching(NSPredicate(format: "label IN {'結束鍵盤語音', 'End keyboard voice'}")).firstMatch
        if end.exists { end.tap() }
    }

    /// iPad 沒有 iOS 26 iPhone 那條系統地球列（11-13 使用者：「iPad 沒有地球可以換輸入法」）：
    /// 語音面與打字面都要有地球鍵，而且點了真的會換到下一個輸入法。
    func testGlobeKeySwitchesKeyboard() {
        let app = launch(["-utuvo.type.ios.keyboardGuideDismissed", "YES"])
        tab(app, "歷史")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        sleep(1)
        let orb = app.descendants(matching: .any)["utuvoKeyboardOrb"]
        if !orb.waitForExistence(timeout: 3) {
            let globe = app.buttons.matching(NSPredicate(format: "label IN {'Next keyboard', '下一個鍵盤', '下一个键盘'}")).firstMatch
            if globe.waitForExistence(timeout: 4) {
                globe.press(forDuration: 1.2)
                let pick = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'UTUVO Type'")).firstMatch
                if pick.waitForExistence(timeout: 4) { pick.tap() }
            }
        }
        XCTAssertTrue(orb.waitForExistence(timeout: 5), "切不到 UTUVO Type 鍵盤")
        let ours = app.descendants(matching: .any)["utuvoGlobeKey"]
        XCTAssertTrue(ours.waitForExistence(timeout: 3), "語音面沒有地球鍵：\n\(app.debugDescription)")
        shot("globe-1-voice")
        // 打字面（EN）也要有。
        let english = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN {'英文鍵盤', 'English keyboard', 'English Keyboard'}")).firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 3))
        english.tap()
        sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["utuvoGlobeKey"].waitForExistence(timeout: 3), "打字面沒有地球鍵")
        shot("globe-2-typing")
        // 點一下：換到下一個輸入法，UTUVO Type 的鍵盤要消失。
        app.descendants(matching: .any)["utuvoGlobeKey"].firstMatch.tap()
        sleep(2)
        shot("globe-3-after-tap")
        XCTAssertFalse(app.descendants(matching: .any)["utuvoGlobeKey"].exists, "點了地球鍵還停在 UTUVO Type")
        // 第一次換鍵盤系統會跳「快速切換鍵盤」說明，按掉免得擋住後面的測試。
        let cont = app.buttons.matching(NSPredicate(format: "label IN {'Continue', '繼續', '继续'}")).firstMatch
        if cont.waitForExistence(timeout: 2) { cont.tap() }
    }

    /// 重現（11-13 使用者）：iPad 上按 UTUVO Type 鍵盤的「換行」會直接送出。
    /// 在「訊息」先打一段字，按語音面右下的換行鈕，看輸入框是多一行還是被送出（框被清空）。
    func testReturnKeyInHostApp() {
        let host = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
        host.launch()
        for label in ["Continue", "Not Now", "OK"] where host.buttons[label].waitForExistence(timeout: 1) { host.buttons[label].tap() }
        let thread = host.cells.firstMatch
        if thread.waitForExistence(timeout: 4) { thread.tap() }
        let body = host.textFields["messageBodyField"]
        XCTAssertTrue(body.waitForExistence(timeout: 5), "找不到訊息輸入框：\n\(host.debugDescription)")
        body.tap()
        sleep(2)
        let bar = host.otherElements["LeftButtonBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 3), "找不到鍵盤上方系統工具列")
        let window = host.windows.firstMatch.frame
        let keyboardTop = bar.frame.maxY
        // 語音面：右欄最下面那顆是換行（光球中心往下 50 pt；右欄在置中 720 pt 那欄的右緣內）。
        let guideRight = window.midX + min(window.width, 720) / 2
        let returnPoint = CGVector(dx: guideRight - 16 - 22, dy: keyboardTop + 132 + 50)
        host.typeText("第一行")
        sleep(1)
        let before = (body.value as? String) ?? ""
        shot("return-0-before")
        host.coordinate(withNormalizedOffset: .zero).withOffset(returnPoint).tap()
        sleep(2)
        let after = (body.value as? String) ?? ""
        shot("return-1-after-voice-return")
        print("RETURN-VOICE before=\(before.debugDescription) after=\(after.debugDescription) keyboardTop=\(keyboardTop) point=\(returnPoint)")
        // 按住「換行」＝只換行（U+2028），給把 "\n" 當送出的宿主用（11-13 iPad 桌面模式的 Muse）。
        host.coordinate(withNormalizedOffset: .zero).withOffset(returnPoint).press(forDuration: 1.0)
        sleep(2)
        let held = (body.value as? String) ?? ""
        shot("return-2-after-hold")
        print("RETURN-HOLD after=\(held.debugDescription)")
        XCTAssertTrue(held.hasPrefix("第一行"), "按住換行不該送出訊息：\(held.debugDescription)")
        XCTAssertEqual(held.filter { $0 == "\u{2028}" }.count, 1, "按住換行應該只插一個 U+2028（不能再補一個 \\n）：\(held.debugDescription)")
    }

    /// 鍵盤叫起主 App 的專用畫面（KeyboardSessionScreen）：直向／橫向各截一張。
    func testSessionScreen() {
        for (orientation, tag) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            sleep(1)
            let app = launch(["-utuvo.type.ios.keyboardGuideDismissed", "YES"])
            XCUIDevice.shared.system.open(URL(string: "utuvotype://voice?lang=zh-TW&id=ipad-shot-\(tag)")!)
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let open = springboard.buttons.matching(NSPredicate(format: "label IN {'Open', '打開', '開啟'}")).firstMatch
            if open.waitForExistence(timeout: 3) { open.tap() }
            // 第一次會問麥克風／語音辨識權限（QA 模擬器上直接允許）。
            for _ in 0..<2 {
                let allow = springboard.buttons.matching(NSPredicate(format: "label IN {'Allow', 'OK', '允許', '好'}")).firstMatch
                if allow.waitForExistence(timeout: 3) { allow.tap() }
            }
            let screen = app.descendants(matching: .any)["keyboardSessionScreen"]
            XCTAssertTrue(screen.waitForExistence(timeout: 8), "沒出現鍵盤工作階段畫面：\n\(app.debugDescription)")
            sleep(2)
            shot("session-\(tag)")
            let end = app.buttons.matching(NSPredicate(format: "label == %@", "結束鍵盤語音")).firstMatch
            if end.exists { end.tap() }
            app.terminate()
        }
    }

    /// 走「設定」加入 UTUVO Type 鍵盤（iPad 的設定是左右分欄）。系統語言英文／繁中／简中都認得。
    private func enableKeyboard() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        for labels in [["General", "一般", "通用"], ["Keyboard", "鍵盤", "键盘"]] {
            let cell = settings.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 5), "找不到 \(labels)：\n\(settings.debugDescription)")
            cell.tap()
            sleep(1)
        }
        let list = settings.cells["KEYBOARDS"]
        XCTAssertTrue(list.waitForExistence(timeout: 5), "\(settings.debugDescription)")
        list.tap()
        sleep(1)
        if settings.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'UTUVO Type'")).firstMatch.waitForExistence(timeout: 2) {
            settings.terminate(); return
        }
        let add = settings.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Add New Keyboard' OR label BEGINSWITH '新增鍵盤' OR label BEGINSWITH '添加新键盘'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "\(settings.debugDescription)")
        add.tap()
        let ours = settings.descendants(matching: .any).matching(NSPredicate(format: "label == 'UTUVO Type'")).firstMatch
        XCTAssertTrue(ours.waitForExistence(timeout: 5), "新增鍵盤清單沒有 UTUVO Type：\n\(settings.debugDescription)")
        ours.tap()
        sleep(1)
        settings.terminate()
    }
}
