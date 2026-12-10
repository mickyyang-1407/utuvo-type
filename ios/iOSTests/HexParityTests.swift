import XCTest
import AVFAudio
@testable import UTUVOTypeiOS

/// 對齊 Hex iOS 的四項（回到哪個 App、藍牙耳機麥克風、系統入口聽寫自動複製、設定引導卡即時狀態）。
final class HexParityTests: XCTestCase {
    private var savedSelected: Any?
    private var savedRecent: Any?

    override func setUp() {
        super.setUp()
        savedSelected = ReturnApps.defaults.object(forKey: ReturnApps.selectedKey)
        savedRecent = ReturnApps.defaults.object(forKey: ReturnApps.recentKey)
        ReturnApps.defaults.removeObject(forKey: ReturnApps.selectedKey)
        ReturnApps.defaults.removeObject(forKey: ReturnApps.recentKey)
    }

    override func tearDown() {
        ReturnApps.defaults.set(savedSelected, forKey: ReturnApps.selectedKey)
        ReturnApps.defaults.set(savedRecent, forKey: ReturnApps.recentKey)
        super.tearDown()
    }

    // MARK: 回到哪個 App

    func testEveryChoosableAppHasAVerifiedReturnURL() {
        for app in ReturnApps.catalog {
            XCTAssertNotNil(KnownAppSchemes.returnURL(forHostId: app.id), "\(app.name) (\(app.id)) 沒有回去的網址")
            XCTAssertTrue(VoiceBridge.isPlausibleBundleID(app.id), app.id)
        }
        XCTAssertEqual(Set(ReturnApps.catalog.map(\.id)).count, ReturnApps.catalog.count, "清單有重複")
        for id in ReturnApps.defaultQuickIDs {
            XCTAssertNotNil(ReturnApps.app(for: id), "預設快捷 \(id) 不在清單裡")
        }
    }

    func testMessagesReturnsToTheConversationNotComposeSheet() {
        // KnownAppSchemes 的實機結論：訊息要用 ichat://，sms:// 會跳到「新訊息」。
        XCTAssertEqual(KnownAppSchemes.returnURL(forHostId: "com.apple.MobileSMS")?.scheme, "ichat")
    }

    func testDefaultIsManualSoNothingChangesUntilTheUserPicks() {
        XCTAssertNil(ReturnApps.selectedID)
        XCTAssertNil(ReturnApps.returnTarget(detectedHost: nil))
    }

    func testPickingAnAppIsRememberedAndSentWithColdStart() {
        ReturnApps.selectedID = "jp.naver.line"
        XCTAssertEqual(ReturnApps.selected?.name, "LINE")
        XCTAssertEqual(ReturnApps.returnTarget(detectedHost: nil), "jp.naver.line")
        // 真的認得出宿主（除錯版）時，宿主優先。
        XCTAssertEqual(ReturnApps.returnTarget(detectedHost: "com.apple.mobilenotes"), "com.apple.mobilenotes")
        let url = VoiceBridge.sessionURL(language: "zh-TW", commandID: UUID(), returnTo: ReturnApps.returnTarget(detectedHost: nil))
        XCTAssertEqual(VoiceBridge.parseSessionURL(url)?.returnTo, "jp.naver.line")
        ReturnApps.selectedID = nil
        XCTAssertNil(ReturnApps.selectedID)
    }

    func testUnknownOrStaleSelectionIsIgnored() {
        ReturnApps.defaults.set("com.example.removed", forKey: ReturnApps.selectedKey)
        XCTAssertNil(ReturnApps.selectedID, "不在清單裡的值不能拿去開網址")
        ReturnApps.selectedID = "com.example.removed"
        XCTAssertNil(ReturnApps.defaults.string(forKey: ReturnApps.selectedKey))
    }

    func testQuickListKeepsDefaultPositionsAndSurfacesRecentExtras() {
        XCTAssertEqual(ReturnApps.quickIDs(recent: []), ReturnApps.defaultQuickIDs)
        let ids = ReturnApps.quickIDs(recent: ["com.tinyspeck.chatlyio", "jp.naver.line", "notion.id"])
        XCTAssertEqual(Array(ids.prefix(2)), ["com.tinyspeck.chatlyio", "notion.id"], "最近挑過、不在預設裡的排前面")
        XCTAssertEqual(ids.count, ReturnApps.quickLimit)
        XCTAssertEqual(Set(ids).count, ids.count, "不能重複")
        let many = ReturnApps.quickIDs(recent: ["a.b.c1", "a.b.c2", "a.b.c3", "a.b.c4"])
        XCTAssertEqual(many.filter { $0.hasPrefix("a.b.") }.count, 3, "額外的最多 3 個")
    }

    func testRecentIsMostRecentFirstWithoutDuplicates() {
        XCTAssertEqual(ReturnApps.bumpRecent(["x.y.a", "x.y.b"], with: "x.y.b"), ["x.y.b", "x.y.a"])
        XCTAssertEqual(ReturnApps.bumpRecent((0..<10).map { "x.y.\($0)" }, with: "x.y.new").count, 8)
    }

    // MARK: 藍牙耳機麥克風

    func testBluetoothMicIsOptIn() {
        XCTAssertFalse(VoiceAudioSession.options(bluetoothMic: false).contains(.allowBluetoothHFP), "預設不能把耳機降成電話音質")
        XCTAssertTrue(VoiceAudioSession.options(bluetoothMic: false).contains(.allowBluetoothA2DP))
        let on = VoiceAudioSession.options(bluetoothMic: true)
        XCTAssertTrue(on.contains(.allowBluetoothHFP))
        XCTAssertTrue(on.contains(.mixWithOthers), "打開藍牙麥克風也不能打斷別人的音樂")
    }

    // MARK: 動作按鈕／Siri／捷徑：講完自動複製

    func testSystemStartedTakeIsCopiedOnce() {
        var arming = AutoCopyArming()
        arming.armForSystemStart()
        arming.recordingStarted()
        XCTAssertFalse(arming.shouldCopy(output: "  "), "空白不複製")
        XCTAssertTrue(arming.shouldCopy(output: "明天三點開會"))
        XCTAssertFalse(arming.shouldCopy(output: "下一句"), "只複製那一句")
    }

    func testUserStartedTakeAfterwardIsNotCopied() {
        var arming = AutoCopyArming()
        arming.armForSystemStart()
        arming.recordingStarted()      // 系統入口開的那一句
        arming.recordingStarted()      // 沒講出東西，使用者自己點光球再開一句
        XCTAssertFalse(arming.shouldCopy(output: "自己開的"))
    }

    func testRequestsArePendingUntilTaken() async {
        await MainActor.run {
            let bus = SystemDictationRequests.shared
            _ = bus.takePending()
            let before = bus.requestCount
            bus.requestToggle()
            XCTAssertEqual(bus.requestCount, before &+ 1)
            XCTAssertTrue(bus.takePending())
            XCTAssertFalse(bus.takePending(), "同一次只能消化一次（冷啟動畫面出現時才消化）")
        }
    }

    // MARK: 設定引導卡

    func testKeyboardAddedPrefersTheSystemList() {
        let id = KeyboardSetupStatus.keyboardBundleID
        XCTAssertTrue(KeyboardSetupStatus.keyboardAdded(enabledKeyboards: ["en_US@sw=QWERTY", id], seen: false, fullAccess: false))
        XCTAssertFalse(KeyboardSetupStatus.keyboardAdded(enabledKeyboards: ["en_US@sw=QWERTY"], seen: true, fullAccess: true),
                       "移除鍵盤後要變回未完成")
        XCTAssertTrue(KeyboardSetupStatus.keyboardAdded(enabledKeyboards: nil, seen: true, fullAccess: false))
        XCTAssertFalse(KeyboardSetupStatus.keyboardAdded(enabledKeyboards: nil, seen: false, fullAccess: false))
    }

    func testSetupIsCompleteOnlyWithAllThree() {
        XCTAssertTrue(KeyboardSetupStatus(keyboardAdded: true, fullAccess: true, microphone: .granted).isComplete)
        XCTAssertFalse(KeyboardSetupStatus(keyboardAdded: true, fullAccess: false, microphone: .granted).isComplete)
        XCTAssertFalse(KeyboardSetupStatus(keyboardAdded: true, fullAccess: true, microphone: .undetermined).isComplete)
    }
}
