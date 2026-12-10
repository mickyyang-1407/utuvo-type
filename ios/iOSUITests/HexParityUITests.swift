import XCTest

/// 對齊 Hex iOS 的實機流程（2026-11-14）：`TEST_RUNNER_UTUVO_HEX_SHOTS=1` 才跑。
/// `TEST_RUNNER_UTUVO_SHOT_DIR` 有設就另存 PNG；`TEST_RUNNER_UTUVO_SHOT_LOCALE=en` 截英文介面。
/// 要在已加入 UTUVO Type 鍵盤的模擬器上跑（`IPadLayoutShots.testKeyboard` 會加）。
@MainActor
final class HexParityUITests: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UTUVO_HEX_SHOTS"] == "1", "只在對齊 Hex 驗收時跑")
        continueAfterFailure = true
    }

    var english: Bool { ProcessInfo.processInfo.environment["UTUVO_SHOT_LOCALE"] == "en" }
    var tag: String { english ? "en" : "zh" }
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        if let dir = ProcessInfo.processInfo.environment["UTUVO_SHOT_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(tag)-\(name).png"))
        }
        let a = XCTAttachment(screenshot: screenshot)
        a.name = "\(tag)-\(name)"
        a.lifetime = .keepAlways
        add(a)
    }

    func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = (english
            ? ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-utuvo.type.ios.language", "en-US", "-utuvo.type.keyboard.language", "en-US"]
            : ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-utuvo.type.ios.language", "zh-TW", "-utuvo.type.keyboard.language", "zh-TW"])
            + ["-utuvo.type.ios.seedHistory", "YES", "-utuvo.type.ios.seedUsage", "YES"] + extra
        app.launch()
        sleep(3)
        return app
    }

    func element(_ app: XCUIApplication, labels: [String]) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).firstMatch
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

    func allowSystemPrompts() {
        for _ in 0..<3 {
            let allow = springboard.buttons.matching(NSPredicate(format: "label IN {'Allow', 'OK', 'Open', '允許', '好', '打開'}")).firstMatch
            if allow.waitForExistence(timeout: 2) { allow.tap() } else { return }
        }
    }

    /// 設定頁：「開麥克風後回到」挑一個 App；`id` 為 nil＝不自動。
    func chooseReturnApp(_ name: String?) {
        let app = launch(["-utuvo.type.ios.debugTab", "2"])
        let picker = app.descendants(matching: .any)["returnAppPicker"]
        for _ in 0..<8 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 3), "找不到「開麥克風後回到」：\n\(app.debugDescription)")
        picker.tap()
        sleep(1)
        let label = name ?? (english ? "Off (swipe back yourself)" : "不自動（自己滑回去）")
        let option = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 3), "選單沒有 \(label)：\n\(app.debugDescription)")
        option.tap()
        sleep(1)
        shot("settings-return-\(name ?? "off")")
    }

    /// 設定 → 一般 → 鍵盤 → 鍵盤 → UTUVO Type → 允許完整取用（真使用者一定會開；沒開時 ↩ 鍵與冷啟動都不會出現）。
    func enableFullAccess() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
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
        let ours = settings.cells.matching(NSPredicate(format: "label BEGINSWITH 'UTUVO Type'")).firstMatch
        XCTAssertTrue(ours.waitForExistence(timeout: 5), "鍵盤清單沒有 UTUVO Type：\n\(settings.debugDescription)")
        ours.tap()
        sleep(1)
        let toggle = settings.switches.firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "找不到允許完整取用開關：\n\(settings.debugDescription)")
        if toggle.value as? String != "1" {
            // iOS 26+ 的開關要點在開關本體（右側），點整列不會切。
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            let allow = settings.alerts.buttons.matching(NSPredicate(format: "label IN {'允許', 'Allow'}")).firstMatch
            if allow.waitForExistence(timeout: 4) { sleep(1); allow.tap() }
            sleep(1)
        }
        XCTAssertEqual(toggle.value as? String, "1", "允許完整取用沒有打開：\n\(settings.debugDescription)")
        settings.terminate()
    }

    /// 打開「訊息」的輸入框、切到 UTUVO Type 鍵盤，回傳訊息 App。
    func messagesWithOurKeyboard() -> XCUIApplication {
        let host = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
        host.terminate()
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
        return host
    }

    /// 主流程：設定選「訊息」→ 在訊息裡點光球 → 跳去 UTUVO Type 開麥克風 → 自動回到訊息。
    func testAutoReturnToChosenApp() {
        // 設定卡：還沒開完整取用時要看得到哪一步沒做（跑之前先清掉 App Group 的工作階段狀態）。
        _ = launch(["-utuvo.type.ios.keyboardGuideDismissed", "NO"])
        shot("0-setup-card-before")
        enableFullAccess()
        chooseReturnApp(english ? "Messages" : "訊息")
        let type = XCUIApplication()
        type.terminate()
        let host = messagesWithOurKeyboard()
        let chip = host.descendants(matching: .any)["utuvoKeyboardReturnChip"]
        if chip.waitForExistence(timeout: 3) {
            print("RETURN CHIP label=\(chip.label) value=\(String(describing: chip.value))")
            shot("1-keyboard-chip")
            chip.tap()
            sleep(1)
            shot("2-keyboard-return-picker")
            chip.tap()   // 收起面板
            sleep(1)
        } else {
            print("⚠️ AX 樹找不到 ↩ 鍵（模擬器常接不到第三方鍵盤元素），只截圖")
            shot("1-keyboard-chip")
        }
        let orb = host.descendants(matching: .any)["utuvoKeyboardOrb"]
        if orb.waitForExistence(timeout: 3) {
            orb.tap()
        } else if UIDevice.current.userInterfaceIdiom == .phone {
            // 模擬器的無障礙樹常接不到第三方鍵盤元素：iPhone 直式光球中心約在畫面高度 79.5%（截圖量的）。
            host.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.795)).tap()
        } else {
            let bar = host.otherElements["LeftButtonBar"]
            XCTAssertTrue(bar.waitForExistence(timeout: 3), "找不到鍵盤上方的系統工具列：\n\(host.debugDescription)")
            let point = CGVector(dx: host.windows.firstMatch.frame.midX, dy: bar.frame.maxY + 132)
            host.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
        }
        var sawType = false
        var backInMessages = false
        for t in 1...12 {
            sleep(1)
            allowSystemPrompts()
            let typeState = state(type), hostState = state(host)
            print("T+\(t)s type=\(typeState) messages=\(hostState)")
            if typeState == "FG" { sawType = true }
            // 「回到訊息」＝UTUVO Type 已經離開前景、訊息在前景（iPad 上兩個可能同時算前景，不能只看訊息）。
            if sawType && typeState != "FG" && hostState == "FG" { backInMessages = true; shot("3-back-in-messages"); break }
            if t == 2 { shot("3-type-opened") }
        }
        XCTAssertTrue(sawType, "點光球後沒有跳去 UTUVO Type 開麥克風")
        XCTAssertTrue(backInMessages, "開好麥克風後沒有自動回到訊息")
        // 收尾：結束鍵盤語音，設定改回不自動。
        type.activate()
        sleep(2)
        let end = element(type, labels: ["結束鍵盤語音", "End keyboard voice"])
        if end.waitForExistence(timeout: 3) { end.tap() }
        chooseReturnApp(nil)
        // 完整取用打開、鍵盤出現過之後，設定卡三項都打勾就收起來。
        _ = launch(["-utuvo.type.ios.keyboardGuideDismissed", "NO"])
        shot("10-setup-card-after")
    }

    /// 鍵盤上的 ↩ 面板截圖（AX 樹常接不到第三方鍵盤元素：找不到就用位置點）。
    func testKeyboardReturnPickerShot() {
        chooseReturnApp(english ? "Messages" : "訊息")
        XCUIApplication().terminate()
        let host = messagesWithOurKeyboard()
        let chip = host.descendants(matching: .any)["utuvoKeyboardReturnChip"]
        if chip.waitForExistence(timeout: 3) {
            chip.tap()
        } else if UIDevice.current.userInterfaceIdiom == .phone {
            // iPhone 直式：↩ 鍵在頂列「聽寫」左邊（截圖量的位置）。
            host.coordinate(withNormalizedOffset: CGVector(dx: english ? 0.418 : 0.536, dy: 0.674)).tap()
        }
        sleep(1)
        shot("2-keyboard-return-picker")
        host.terminate()
        chooseReturnApp(nil)
    }

    /// 開麥克風畫面：沒選回去目標時有一排 App 快捷鈕；點一個沒裝的 App 要明講沒跳成。
    func testSessionScreenChips() {
        let app = launch()
        XCUIDevice.shared.system.open(URL(string: "utuvotype://voice?lang=\(english ? "en-US" : "zh-TW")&id=hex-shot")!)
        let open = springboard.buttons.matching(NSPredicate(format: "label IN {'Open', '打開', '開啟'}")).firstMatch
        if open.waitForExistence(timeout: 3) { open.tap() }
        allowSystemPrompts()
        let screen = app.descendants(matching: .any)["keyboardSessionScreen"]
        XCTAssertTrue(screen.waitForExistence(timeout: 8), "沒出現鍵盤工作階段畫面：\n\(app.debugDescription)")
        sleep(2)
        let line = app.descendants(matching: .any)["returnAppChip-jp.naver.line"]
        XCTAssertTrue(line.waitForExistence(timeout: 3), "沒有 App 快捷鈕：\n\(app.debugDescription)")
        shot("4-session-chips")
        line.tap()   // 模擬器沒裝 LINE
        sleep(3)
        let failed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'LINE'")).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 3), "跳不回 LINE 時沒有提示：\n\(app.debugDescription)")
        print("FAILED NOTE \(failed.label)")
        shot("5-session-return-failed")
        let end = element(app, labels: ["結束鍵盤語音", "End keyboard voice"])
        if end.exists { end.tap() }
        sleep(1)
        chooseReturnApp(nil)
    }

    /// 設定頁兩個新選項；主畫面設定卡的即時打勾。
    func testSettingsAndSetupCard() {
        let app = launch(["-utuvo.type.ios.debugTab", "2"])
        let picker = app.descendants(matching: .any)["returnAppPicker"]
        for _ in 0..<8 where !picker.isHittable { app.swipeUp() }
        shot("6-settings-keyboard")
        let bluetooth = app.descendants(matching: .any)["bluetoothMicToggle"]
        for _ in 0..<8 where !bluetooth.isHittable { app.swipeUp() }
        XCTAssertTrue(bluetooth.exists, "找不到藍牙耳機麥克風開關：\n\(app.debugDescription)")
        XCTAssertEqual(bluetooth.value as? String, "0", "藍牙耳機麥克風預設要關")
        shot("7-settings-mic")
        let home = launch(["-utuvo.type.ios.keyboardGuideDismissed", "NO"])
        sleep(2)
        shot("8-home-setup-card")
        _ = home
    }

    /// 動作按鈕／捷徑：執行一次＝切到聽寫分頁並開始（模擬器沒麥克風，看得到開始的嘗試即可）。
    func testSystemDictateEntry() {
        let app = launch(["-utuvo.type.ios.debugTab", "2", "-utuvo.type.debug.systemDictate", "YES",
                          "-utuvo.type.ios.keyboardGuideDismissed", "YES"])
        allowSystemPrompts()
        sleep(3)
        // iPad 的分頁列在上方、不是 tabBars：用分頁標籤找。
        let dictateTab = app.buttons.matching(NSPredicate(format: "label IN {'聽寫', 'Dictate'}")).firstMatch
        XCTAssertTrue(dictateTab.waitForExistence(timeout: 3), "找不到聽寫分頁：\n\(app.debugDescription)")
        XCTAssertTrue(dictateTab.isSelected, "執行「用 UTUVO Type 聽寫」後要切到聽寫分頁：\n\(app.debugDescription)")
        shot("9-system-dictate")
    }
}
