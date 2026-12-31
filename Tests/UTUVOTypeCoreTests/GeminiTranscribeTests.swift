import XCTest
@testable import UTUVOTypeCore

final class GeminiTranscribeTests: XCTestCase {
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func testRequestMatchesOfficialFormat() throws {
        let audio = Data([1, 2, 3])
        let request = try GeminiTranscribe.request(key: "fake", audio: audio, mimeType: "audio/mp4",
                                                   language: "zh-TW", hotwords: ["Atmos", "", "混音"])
        XCTAssertEqual(request.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-transcribe-1:generateContent")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "fake")
        XCTAssertFalse(request.url!.absoluteString.contains("fake"), "key 不准出現在網址")
        let obj = try body(request)
        let parts = try XCTUnwrap((obj["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 1, "只送聲音，不送文字指示（聽寫模型會把指示當成要聽的東西）")
        let inline = try XCTUnwrap(parts[0]["inlineData"] as? [String: Any])
        XCTAssertEqual(inline["mimeType"] as? String, "audio/m4a", "官方清單沒有 audio/mp4")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(inline["data"] as? String)), audio)
        let generation = try XCTUnwrap(obj["generationConfig"] as? [String: Any])
        XCTAssertEqual(Set(generation.keys), ["audioTranscriptionConfig"], "不帶聊天模型才有的 temperature／thinkingConfig")
        let config = try XCTUnwrap(generation["audioTranscriptionConfig"] as? [String: Any])
        XCTAssertEqual(config["languageCodes"] as? [String], ["cmn-Hans-CN", "en-US"])
        XCTAssertEqual(config["customVocabulary"] as? [String], ["Atmos", "混音"])
    }

    func testVocabularyIsOmittedWhenEmptyAndCappedAtOfficialLimit() throws {
        let none = try body(GeminiTranscribe.request(key: "k", audio: Data([0]), mimeType: "audio/wav", language: "en-US", hotwords: []))
        let config = try XCTUnwrap((none["generationConfig"] as? [String: Any])?["audioTranscriptionConfig"] as? [String: Any])
        XCTAssertNil(config["customVocabulary"])
        XCTAssertEqual(config["languageCodes"] as? [String], ["en-US"])
        let many = try body(GeminiTranscribe.request(key: "k", audio: Data([0]), mimeType: "audio/wav", language: "zh",
                                                     hotwords: (0..<1_500).map { "w\($0)" }))
        let words = ((many["generationConfig"] as? [String: Any])?["audioTranscriptionConfig"] as? [String: Any])?["customVocabulary"] as? [String]
        XCTAssertEqual(words?.count, 1_000)
    }

    func testLanguageCodes() {
        XCTAssertEqual(GeminiTranscribe.languageCodes(for: "zh-CN"), ["cmn-Hans-CN", "en-US"])
        XCTAssertEqual(GeminiTranscribe.languageCodes(for: "yue"), ["yue-Hant-HK", "en-US"])
        XCTAssertEqual(GeminiTranscribe.languageCodes(for: "ja-JP"), [], "不認得的語言交給模型自己判斷")
    }
}
