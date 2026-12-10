import XCTest

/// 對齊 Typeless 行動鍵盤（wave 3，2026-11-14）：✕ 取消不貼、每段聽寫可一鍵復原、按住沒滑不翻譯。
/// 跟 `HexParityUITests` 共用同一組輔助與開關（`TEST_RUNNER_UTUVO_HEX_SHOTS=1`）。
/// 模擬器的主 app 用假辨識（逐字吐「明天下午三點…」），所以可以走完真的鍵盤↔主 app 流程。
extension HexParityUITests {
    private func bodyText(_ host: XCUIApplication) -> String {
        let body = host.textFields["messageBodyField"]
        let value = body.value as? String ?? ""
        return value == body.placeholderValue ? "" : value
    }

    private func keyboardItem(_ host: XCUIApplication, _ identifier: String) -> XCUIElement {
        host.descendants(matching: .any)[identifier]
    }

    private func orbCoordinate(_ host: XCUIApplication) -> XCUICoordinate {
        let orb = keyboardItem(host, "utuvoKeyboardOrb")
        if orb.waitForExistence(timeout: 2) { return orb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }
        if UIDevice.current.userInterfaceIdiom == .phone {
            return host.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.795))
        }
        let bar = host.otherElements["LeftButtonBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 3), "找不到鍵盤上方的系統工具列：\n\(host.debugDescription)")
        let point = CGVector(dx: host.windows.firstMatch.frame.midX, dy: bar.frame.maxY + 132)
        return host.coordinate(withNormalizedOffset: .zero).withOffset(point)
    }

    /// 等訊息輸入框出現文字（或確定一直是空的）。
    private func waitForBody(_ host: XCUIApplication, nonEmpty: Bool, seconds: Int) -> String {
        var text = bodyText(host)
        for _ in 0..<(seconds * 2) {
            if text.isEmpty != nonEmpty { return text }
            usleep(500_000)
            text = bodyText(host)
        }
        return text
    }

    func testTypelessCancelUndoAndHoldTrap() {
        enableFullAccess()
        chooseReturnApp(english ? "Messages" : "訊息")
        let type = XCUIApplication()
        type.terminate()
        let host = messagesWithOurKeyboard()
        XCTAssertEqual(bodyText(host), "", "開始前輸入框應該是空的")

        // ① 冷啟動：點光球 → 跳去開麥克風 → 自動回到訊息，鍵盤已經在錄（假辨識逐字吐）。
        orbCoordinate(host).tap()
        var back = false
        for _ in 1...12 {
            sleep(1)
            allowSystemPrompts()
            if state(type) != "FG" && state(host) == "FG" { back = true; break }
        }
        XCTAssertTrue(back, "開好麥克風後沒有自動回到訊息")
        sleep(2)
        shot("w3-1-recording-with-cancel")

        // ② ✕ 取消：這一段整個丟掉，輸入框不能出現任何字。
        let cancel = keyboardItem(host, "utuvoKeyboardCancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 3), "錄音中找不到 ✕ 取消鍵：\n\(host.debugDescription)")
        cancel.tap()
        let afterCancel = waitForBody(host, nonEmpty: true, seconds: 5)
        print("W3 after cancel body=\(afterCancel)")
        XCTAssertEqual(afterCancel, "", "取消後還是貼了字")
        XCTAssertFalse(cancel.isHittable, "取消後 ✕ 應該收起來")
        shot("w3-2-cancelled")

        // ③ 再講一段、按停 → 貼上；點「復原」→ 那一段拿掉。
        orbCoordinate(host).tap()
        sleep(4)
        orbCoordinate(host).tap()
        let delivered = waitForBody(host, nonEmpty: true, seconds: 10)
        print("W3 delivered body=\(delivered)")
        XCTAssertTrue(delivered.contains(english ? "明天" : "明天"), "聽寫沒有貼上：\(delivered)")
        shot("w3-3-delivered-with-undo")
        let undo = keyboardItem(host, "utuvoKeyboardUndo")
        XCTAssertTrue(undo.waitForExistence(timeout: 3), "聽寫完沒有復原鍵：\n\(host.debugDescription)")
        undo.tap()
        let afterUndo = waitForBody(host, nonEmpty: false, seconds: 4)
        print("W3 after undo body=\(afterUndo)")
        XCTAssertEqual(afterUndo, "", "復原後那段聽寫還在")
        shot("w3-4-undone")

        // ④ 按住光球不滑就放開：不能開始翻譯（以前會預設翻成中間那個語言）。
        orbCoordinate(host).press(forDuration: 1.4)
        sleep(1)
        shot("w3-5-hold-without-slide")
        XCTAssertFalse(keyboardItem(host, "utuvoKeyboardCancel").isHittable, "按住沒滑卻開始錄音了")
        let afterHold = waitForBody(host, nonEmpty: true, seconds: 6)
        print("W3 after hold body=\(afterHold)")
        XCTAssertEqual(afterHold, "", "按住沒滑卻貼了字")

        // 收尾：結束鍵盤語音，設定改回不自動。
        type.activate()
        sleep(2)
        let end = element(type, labels: ["結束鍵盤語音", "End keyboard voice"])
        if end.waitForExistence(timeout: 3) { end.tap() }
        chooseReturnApp(nil)
    }

    /// 錄音上限：縮短成 30 秒，不按停也會自己收尾並貼上；最後一段時間鍵盤顯示倒數。
    func testRecordingLimitAutoDelivers() {
        enableFullAccess()
        chooseReturnApp(english ? "Messages" : "訊息")
        let type = launch(["-utuvo.type.debug.recordingLimitSeconds", "30"])   // 把縮短的上限寫進 App Group
        type.terminate()
        let host = messagesWithOurKeyboard()
        XCTAssertEqual(bodyText(host), "", "開始前輸入框應該是空的")
        orbCoordinate(host).tap()
        var back = false
        for _ in 1...12 {
            sleep(1)
            allowSystemPrompts()
            if state(type) != "FG" && state(host) == "FG" { back = true; break }
        }
        XCTAssertTrue(back, "開好麥克風後沒有自動回到訊息")
        var delivered = ""
        var shotCountdown = false
        for t in 1...50 {
            sleep(1)
            delivered = bodyText(host)
            if !delivered.isEmpty { print("W3 limit delivered at T+\(t)s body=\(delivered)"); break }
            if !shotCountdown, t >= 22 { shotCountdown = true; shot("w3-6-limit-countdown") }
        }
        XCTAssertFalse(delivered.isEmpty, "到了錄音上限沒有自己收尾貼上")
        shot("w3-7-limit-delivered")
        type.activate()
        sleep(2)
        let end = element(type, labels: ["結束鍵盤語音", "End keyboard voice"])
        if end.waitForExistence(timeout: 3) { end.tap() }
        chooseReturnApp(nil)
        launch(["-utuvo.type.debug.recordingLimitSeconds", "0"]).terminate()   // 清掉縮短的上限
    }

    /// 設定 → 智慧整理：「整理風格」精簡／忠實（截圖給 Micky 看）。
    func testCleanupStyleSettingShot() {
        let app = launch(["-utuvo.type.ios.debugTab", "2"])
        let row = app.descendants(matching: .any)["smartCleanupRow"]
        for _ in 0..<10 where !(row.exists && row.isHittable) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "設定頁找不到智慧整理：\n\(app.debugDescription)")
        row.tap()
        sleep(1)
        let picker = app.descendants(matching: .any)["cleanupStylePicker"]
        for _ in 0..<4 where !(picker.exists && picker.isHittable) { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 3), "找不到整理風格：\n\(app.debugDescription)")
        shot("w3-8-cleanup-style")
    }

    /// 設定 → 關於：「按停到辨識完成」中位數（TF 實機量速度用；這裡用啟動參數塞假資料）。
    func testStopLatencyRowShot() {
        let app = launch(["-utuvo.type.ios.debugTab", "2",
                          "-utuvo.type.stopLatency", "(\"1840,0\", \"920,1\", \"1010,1\", \"880,1\", \"1150,1\")"])
        let row = app.descendants(matching: .any)["stopLatencyRow"]
        for _ in 0..<14 where !(row.exists && row.isHittable) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "關於找不到按停到辨識完成：\n\(app.debugDescription)")
        let text = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        print("W3 latency row: \(text.suffix(300))")
        shot("w3-9-stop-latency")
    }

    /// 打字鍵盤增刪排序：設定關掉 EN 和 简 → 鍵盤語音面左側只剩「繁」、左右滑只在語音⇄繁之間；最後改回全開。
    func testTypingKeyboardsAddRemove() {
        func setKeyboards(englishOn: Bool, hansOn: Bool, shotName: String?) {
            let app = launch(["-utuvo.type.ios.debugTab", "2"])
            let row = app.descendants(matching: .any)["typingKeyboardsRow"]
            for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 5), "設定頁找不到打字鍵盤：\n\(app.debugDescription)")
            row.tap()
            for (id, on) in [("typingKeyboard-english", englishOn), ("typingKeyboard-hans", hansOn)] {
                let toggle = app.switches[id]
                XCTAssertTrue(toggle.waitForExistence(timeout: 5), "找不到 \(id)：\n\(app.debugDescription)")
                if (toggle.value as? String == "1") != on {
                    // 編輯模式下右邊是拖曳把手；開關在列的約 79% 處（點中間會點到文字）。
                    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.79, dy: 0.5)).tap(); sleep(1)
                }
                XCTAssertEqual(toggle.value as? String, on ? "1" : "0", "\(id) 沒切到 \(on)")
            }
            if let shotName { shot(shotName) }
            app.terminate()
        }

        setKeyboards(englishOn: false, hansOn: false, shotName: "w3-10-typing-keyboards")
        let host = messagesWithOurKeyboard()
        sleep(2)
        shot("w3-11-voice-side-only-hant")
        // 鍵盤的無障礙樹在宿主裡不一定讀得到：改看輸入框的位置——三種面高度不同（語音 236、注音 296、英文 262、拼音 262）。
        let field = host.textFields["messageBodyField"]
        func fieldY() -> CGFloat { field.frame.minY }
        let voiceY = fieldY()
        // 語音面左側只剩「繁」且置中（跟光球同高）：點它應該到注音。
        host.coordinate(withNormalizedOffset: CGVector(dx: 0.094, dy: 0.795)).tap()
        sleep(1)
        let afterTap = fieldY()
        print("W3 typing surfaces: afterTapHant=\(afterTap)")
        XCTAssertEqual(voiceY - afterTap, 60, accuracy: 3, "點語音面左側置中那顆應該到注音（高 296）")
        shot("w3-12a-tapped-hant")
        // 左右滑的順序（語音 → 啟用的 → 回語音）由 TypingSurfacesTests 驗；XCUITest 的拖曳送不進鍵盤擴充，這裡不測。
        // 只開了一種打字鍵盤：右上的切換鍵點了不換（以前會輪到 EN／简）。
        host.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.60)).tap()
        sleep(2)
        XCTAssertEqual(fieldY(), afterTap, accuracy: 3, "只開注音時，切換鍵不該換到別的鍵盤")
        host.coordinate(withNormalizedOffset: CGVector(dx: 0.114, dy: 0.60)).tap()   // 左上「語音」回語音面
        sleep(2)
        XCTAssertEqual(fieldY(), voiceY, accuracy: 3, "點「語音」應該回語音面")
        setKeyboards(englishOn: true, hansOn: true, shotName: nil)
    }
}

