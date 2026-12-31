import Foundation

/// Google 專門做聽寫的模型 Gemini Transcribe 1（2026-12-10 推出；Mac／iPhone 共用請求格式，Android 有對應的 Kotlin 版）。
///
/// 跟原本「Gemini 聊天模型聽音訊」的差別：不給文字指示，語言和專有名詞走 `audioTranscriptionConfig`。
/// 走 `generateContent`（回應格式跟原本一樣），不用會把內容存在 Google 的 Interactions API。
/// 官方文件：https://aistudio.google.com/docs/transcribe?generate-content=true
public enum GeminiTranscribe {
    public static let model = "gemini-transcribe-1"
    public static let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
    /// 官方上限 1,000 個；實際送多少由呼叫端決定。
    public static let maxVocabulary = 1_000

    /// 官方支援清單只有普通話（簡體）與粵語（繁體），台灣繁體由後面的簡轉繁處理；
    /// 中文一律加英文，讓中英夾雜聽得出來。
    public static func languageCodes(for language: String) -> [String] {
        let lower = language.lowercased()
        if lower.hasPrefix("yue") { return ["yue-Hant-HK", "en-US"] }
        if lower.hasPrefix("zh") { return ["cmn-Hans-CN", "en-US"] }
        if lower.hasPrefix("en") { return ["en-US"] }
        return []
    }

    /// 官方清單收 `audio/m4a`，沒有 `audio/mp4`（同一種檔案的另一個名字）。
    public static func mimeType(_ mimeType: String) -> String {
        mimeType == "audio/mp4" ? "audio/m4a" : mimeType
    }

    public static func request(key: String, audio: Data, mimeType: String,
                               language: String, hotwords: [String]) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var config: [String: Any] = ["languageCodes": languageCodes(for: language)]
        let words = hotwords.prefix(maxVocabulary).filter { !$0.isEmpty }
        if !words.isEmpty { config["customVocabulary"] = Array(words) }
        let body: [String: Any] = [
            "contents": [["role": "user",
                          "parts": [["inlineData": ["mimeType": Self.mimeType(mimeType),
                                                    "data": audio.base64EncodedString()]]]]],
            "generationConfig": ["audioTranscriptionConfig": config]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}
