import Foundation

/// BYOK 多服務自動備援策略（純函式，供 Mac / iOS / 測試共用）。
/// 當主服務遇到 401/403/408/429/5xx 或傳輸逾時／斷線時，依設定挑選下一個有有效金鑰的備援服務；
/// 若是把關拒收（`rejected`）或使用者取消（`cancelled`），絕不改換其他模型重試。
public enum CloudFailoverPolicy {
    /// 自動備援順序（依 2026 實測表現與 Google 首選策略排序）：Gemini → Claude → OpenAI → Groq → 百鍊。
    public static let defaultOrder: [String] = ["gemini", "claude", "openai", "groq", "dashscope"]

    /// 雲端辨識自動備援順序（Google 首選）：Gemini → Groq → OpenAI。
    public static let defaultASROrder: [String] = ["gemini", "groq", "openai"]

    public static func shouldFailover(httpStatus: Int) -> Bool {
        httpStatus == 401
            || httpStatus == 403
            || httpStatus == 408
            || httpStatus == 429
            || (500...599).contains(httpStatus)
    }

    public static func shouldFailoverASR(reason: String) -> Bool {
        if reason == "transport" || reason == "timeout" || reason == "malformed" {
            return true
        }
        if reason.hasPrefix("http:"), let code = Int(reason.dropFirst("http:".count)) {
            return shouldFailover(httpStatus: code)
        }
        return false
    }

    public static func orderedCandidates(
        primary: String,
        fallbackSetting: String,
        order: [String] = defaultOrder,
        hasKey: (String) -> Bool
    ) -> [String] {
        var result = [primary]
        let setting = fallbackSetting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !setting.isEmpty, setting != "off" else { return result }
        if setting == "auto" {
            if let next = order.first(where: { $0 != primary && hasKey($0) }) {
                result.append(next)
            }
            return result
        }
        if setting != primary, order.contains(setting), hasKey(setting) {
            result.append(setting)
        }
        return result
    }

    public static func orderedASRCandidates(
        primary: String,
        fallbackSetting: String,
        hasKey: (String) -> Bool
    ) -> [String] {
        orderedCandidates(
            primary: primary,
            fallbackSetting: fallbackSetting,
            order: defaultASROrder,
            // Both Gemini recognition modes share one credential.
            hasKey: { candidate in
                if primary == "gemini-transcribe" && candidate == "gemini" { return false }
                return hasKey(candidate)
            }
        )
    }
}
