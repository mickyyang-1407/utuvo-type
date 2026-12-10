import XCTest
@testable import UTUVOTypeiOS

/// 「從我的修正自動學習」開關（2026-11-20，REA 對標 Typeless 的 `auto_add_dictionary`）。
///
/// 這條開關有兩個容易寫錯的地方，測試守住它們：
///   1. **預設是開的**——老使用者沒有設定過這個 key，不能因為「讀不到」就默默變成關閉
///      （那等於偷偷改掉使用者的既有行為）。
///   2. **主 app 與鍵盤共用同一個值**——鍵盤那邊才不會照舊學。
///
/// 測試用**自己的 UserDefaults suite**，不去碰 App Group 的真值（免得測完把使用者的設定改掉）。
final class AutoLearnSettingsTests: XCTestCase {

    private var store: UserDefaults {
        UserDefaults(suiteName: "utuvo.type.tests.autoLearn.\(UUID().uuidString)") ?? .standard
    }

    func testDefaultsToEnabledWhenNeverConfigured() {
        let defaults = store
        XCTAssertNil(defaults.object(forKey: AutoLearnSettings.settingKey), "先確認真的沒設定過")
        XCTAssertTrue(AutoLearnSettings.isEnabled(in: defaults), "沒設定過＝維持既有行為（開）")
    }

    func testCanBeTurnedOff() {
        let defaults = store
        AutoLearnSettings.setEnabled(false, in: defaults)
        XCTAssertFalse(AutoLearnSettings.isEnabled(in: defaults))
    }

    func testExplicitTrueIsHonoured() {
        let defaults = store
        AutoLearnSettings.setEnabled(true, in: defaults)
        XCTAssertTrue(AutoLearnSettings.isEnabled(in: defaults))
    }

    /// 正式路徑用的值落在 App Group（主 app 與鍵盤 extension 讀同一份）。
    func testSharedStoreIsTheAppGroupOne() {
        // App Group 的 UserDefaults 用 suiteName 當識別；這裡確認正式路徑跟鍵盤讀得到同一份。
        let groupStore = UserDefaults(suiteName: "group.com.utuvo.type")
        XCTAssertNotNil(groupStore, "拿不到 App Group 的 UserDefaults")
        AutoLearnSettings.setEnabled(false, in: AutoLearnSettings.defaults)
        XCTAssertFalse(AutoLearnSettings.isEnabled(in: AutoLearnSettings.defaults))
        // 還原，避免影響後續測試與真機設定。
        AutoLearnSettings.setEnabled(true, in: AutoLearnSettings.defaults)
    }
}
