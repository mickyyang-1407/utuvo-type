import AppIntents
import Combine

/// 動作按鈕、背面輕點、Siri、Spotlight、捷徑 App 的入口（對齊 Hex iOS 的 Dictate with Hex）。
///
/// 一按：打開 UTUVO Type、直接開始聽；再按一次（或點光球）：停止，整理好的文字自動複製，
/// 回到任何 App 都能直接貼上。iOS 只在 App 裡（不是鍵盤 extension）准錄音，所以這條路一定會打開 App。
/// Hex 另外做了「不開 App、在動態島錄」的 Live Activity 版本與控制中心按鈕——那兩個要另外一個
/// widget extension target（新的 bundle id 與描述檔），先不做，見 tasks/type-hex-align-2026-11-14。
struct DictateWithUTUVOTypeIntent: AppIntent {
    static var title: LocalizedStringResource { "用 UTUVO Type 聽寫" }
    static var description: IntentDescription {
        IntentDescription("打開 UTUVO Type 直接開始聽；再執行一次就停止，整理好的文字會自動複製，可以貼到任何地方。")
    }
    static var openAppWhenRun: Bool { true }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        SystemDictationRequests.shared.requestToggle()
        return .result()
    }
}

struct UTUVOTypeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DictateWithUTUVOTypeIntent(),
            phrases: [
                "用 \(.applicationName) 聽寫",
                "Dictate with \(.applicationName)",
                "Start \(.applicationName) dictation",
            ],
            shortTitle: "聽寫",
            systemImageName: "mic.fill"
        )
    }
}

/// 系統入口（App Intent）→ 聽寫畫面的訊號。App 可能是冷啟動、畫面還沒出現，所以用「待處理」旗標，
/// 聽寫畫面出現或旗標變動時才消化。
@MainActor
final class SystemDictationRequests: ObservableObject {
    static let shared = SystemDictationRequests()

    /// 每次系統入口觸發 +1（畫面用 onChange 觀察）。
    @Published private(set) var requestCount = 0
    private var pending = false

    func requestToggle() {
        pending = true
        requestCount &+= 1
    }

    /// 取走一次待處理的切換；沒有就回 false。
    func takePending() -> Bool {
        defer { pending = false }
        return pending
    }
}

/// 「這一句講完要自動複製」：只有系統入口開始的那一句才複製，之後使用者自己點光球的不複製。
struct AutoCopyArming: Equatable {
    private(set) var armed = false
    private var startPending = false

    /// 系統入口要開始錄音。
    mutating func armForSystemStart() {
        armed = true
        startPending = true
    }

    /// 錄音開始了：是系統入口開的就保持，否則（使用者自己點光球開新的一句）解除。
    mutating func recordingStarted() {
        if startPending { startPending = false } else { armed = false }
    }

    /// 新的輸出出來了：要複製就回 true，並解除。
    mutating func shouldCopy(output: String) -> Bool {
        guard armed, !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        armed = false
        return true
    }
}
