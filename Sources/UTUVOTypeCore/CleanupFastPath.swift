import Foundation

/// 短句快路徑：這一小段話是不是「已經是最終形式」，整理只會原樣還回來？
///
/// 2026-10-26：Micky 反映 Smart 整理偏慢。對「已經有標點、沒有口頭禪、沒有改口、沒有數字要排版」的短句，
/// 整理幾乎不會改動文字，因此可以直接沿用確定性結果，省掉一次往返。
/// 2026-12-10：若使用者切到自訂整理模式／風格，或出現「，不是，」「，不是喔，」等改口線索，一律送整理。
public enum CleanupFastPath {
    public static let maxLength = 40

    private static let fillers = ["呃", "嗯", "痾", "那個", "就是說", "然後就是", "um", "uh"]
    private static let corrections = ["不對", "改成", "我是說", "應該是", "抱歉", "actually", "i mean"]
    private static let listCues = ["第一", "第二", "第三", "首先", "然後", "接著", "、"]
    private static let numberUnits = ["點", "時", "分", "塊", "元", "號", "月", "日", "萬", "千"]
    private static let hanNumerals: Set<Character> = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千", "萬", "兩"]

    public static func alreadyFinal(_ text: String, hasCustomPreset: Bool = false) -> Bool {
        if hasCustomPreset { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= maxLength else { return false }
        guard let last = trimmed.last, "。！？!?.…".contains(last) else { return false }

        let lowered = trimmed.lowercased()
        if fillers.contains(where: { lowered.contains($0) }) { return false }
        if corrections.contains(where: { lowered.contains($0) }) { return false }
        if Normalizer.applySelfCorrection(trimmed) != trimmed || Normalizer.hasCorrectionCue(trimmed) { return false }
        if listCues.contains(where: { lowered.contains($0) }) { return false }
        if trimmed.contains(where: { "#*`".contains($0) }) { return false }
        if trimmed.contains("\n") || trimmed.hasPrefix("- ") || trimmed.hasPrefix("• ") { return false }
        if needsNumberFormatting(trimmed) { return false }
        return true
    }

    private static func needsNumberFormatting(_ text: String) -> Bool {
        if text.contains(where: { $0.isASCII && $0.isNumber }) { return true }
        let characters = Array(text)
        for index in characters.indices where hanNumerals.contains(characters[index]) {
            let next = index + 1
            if next < characters.count, numberUnits.contains(String(characters[next])) { return true }
        }
        return false
    }
}
