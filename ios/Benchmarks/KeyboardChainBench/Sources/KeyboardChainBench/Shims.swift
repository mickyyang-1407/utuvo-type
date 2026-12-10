// 只為了讓產品原始檔在 macOS 上編得過：KeyboardLogic.swift 需要 UIKit，這裡只補 OnDeviceAssistant 翻譯函式簽名用到的型別。
// 量測路徑（辨識、停頓標點、字典、智慧整理）不會用到它。
struct TranslationTarget: Equatable, Sendable, Identifiable {
    let code: String
    let zh: String
    let en: String
    var id: String { code }
}
