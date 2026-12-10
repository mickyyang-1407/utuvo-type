import Foundation

/// 「從我的修正自動學習」的開關（對標 Typeless 的 `auto_add_dictionary` 設定）。
///
/// Typeless 的鍵盤 bundle 裡有 `auto_add_dictionary` 這個開關字串，代表它是**可以關掉的**——
/// 使用者可以決定要不要讓 App 從自己的修正裡學到錯字。UTUVO Type 原本一定會學，沒有閥：
/// 學到就進字典（使用者仍可逐詞刪除、也可加進忽略清單），但不能整個停掉。
///
/// 放在 App Group 的 UserDefaults（`KeyboardPresence.defaults`）→ **主 app 的設定與鍵盤共用同一個值**，
/// 關掉之後鍵盤那邊立刻生效，不需要重開 App。
enum AutoLearnSettings {
    static let settingKey = "utuvo.type.ios.autoLearnDictionary"
    static var defaults: UserDefaults { KeyboardPresence.defaults }

    /// 預設**開**（跟既有行為一致，不會讓老使用者突然少學一堆詞）。
    /// 讀取時用 `object(forKey:)` 判斷有沒有設定過：沒有＝預設值，
    /// 不能直接用 `bool(forKey:)`（那會把「沒設定過」當成 false，等於默默關掉一個功能）。
    /// 設定頁的說明文字（繁中原文當 key，翻譯檔在 `Localizable.xcstrings`）。
    static var helpText: String {
        String(localized: "從我的修正自動學習：打開後，你把聽錯的字改回來，它會自己學進字典（例：把「即時」改回「及時」）。關掉就不再學，已經學進去的詞不會消失。")
    }

    static var isEnabled: Bool {
        get { isEnabled(in: defaults) }
        set { setEnabled(newValue, in: defaults) }
    }

    /// 測試用：傳入自己的 UserDefaults（不要動 App Group 的值）。
    static func isEnabled(in defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: settingKey) != nil else { return true }
        return defaults.bool(forKey: settingKey)
    }

    /// 測試用：傳入自己的 UserDefaults。
    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults) {
        defaults.set(enabled, forKey: settingKey)
    }
}
