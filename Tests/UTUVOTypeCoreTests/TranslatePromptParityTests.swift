import XCTest
@testable import UTUVOTypeCore

/// modes-1（2026-10-22）：Mac 語音翻譯用跟 iOS／Android 同一句翻譯提示詞。
/// 正本在 `TranslatePrompt`；iOS／Android 那兩份不在這張票能改的範圍，所以讀檔逐字比對——
/// 任何一邊改了字，這裡就紅。
final class TranslatePromptParityTests: XCTestCase {
    private let zh = "\u{1}ZH\u{1}"
    private let en = "\u{1}EN\u{1}"

    private func read(_ relative: String) throws -> String {
        try String(contentsOfFile: TestSupport.repoRoot() + "/" + relative, encoding: .utf8)
    }

    private var core: String { TranslatePrompt.baseSystem(targetZh: zh, targetEn: en) }

    /// iOS 不再自己寫一份：直接呼叫 core（11-17）。這裡確認它真的用 core，而不是又長出自己的字串。
    func testIOSUsesCorePrompt() throws {
        let source = try read("ios/Shared/OnDeviceAssistant.swift")
        XCTAssertTrue(source.contains("TranslatePrompt.system(targetZh: target.zh, targetEn: target.en, targetCode: target.code)"))
        XCTAssertTrue(source.contains("TranslatePrompt.user(text)"))
        XCTAssertTrue(source.contains("TranslatePrompt.accepts(source: text, output: out, targetCode: target.code)"))
        XCTAssertFalse(source.contains("你是翻譯引擎"))
    }

    func testMatchesAndroidAssistant() throws {
        let source = try read("android/app/src/main/kotlin/com/utuvo/type/Assistant.kt")
        let lines = source.components(separatedBy: "\n")
        let index = try XCTUnwrap(lines.firstIndex { $0.contains("fun translateBaseSystem(targetZh: String, targetEn: String)") },
                                  "Android translateBaseSystem 不見了")
        let literal = try XCTUnwrap(lines[index + 1].components(separatedBy: "\"").dropFirst().first)
        let android = literal.replacingOccurrences(of: "$targetZh", with: zh)
            .replacingOccurrences(of: "$targetEn", with: en)
        XCTAssertEqual(core, android)
    }

    /// 範例表兩邊逐列相同（11-17）：Android 那份是 `"code" to listOf("…", "…"),`。
    func testAndroidExampleTableMatches() throws {
        let source = try read("android/app/src/main/kotlin/com/utuvo/type/Assistant.kt")
        var android: [String: [String]] = [:]
        for line in source.components(separatedBy: "\n") where line.contains(" to listOf(") {
            let parts = line.components(separatedBy: "\"")
            guard parts.count >= 6 else { continue }
            android[parts[1]] = [parts[3], parts[5]]
        }
        XCTAssertEqual(android, TranslatePrompt.exampleTranslations)
        let sourcesLine = try XCTUnwrap(source.components(separatedBy: "\n").first { $0.contains("TRANSLATE_EXAMPLE_SOURCES = listOf(") })
        let parts = sourcesLine.components(separatedBy: "\"")
        XCTAssertEqual([parts[1], parts[3]], TranslatePrompt.exampleSources)
    }

    func testFillsNamesAndCleansOutput() {
        let p = TranslatePrompt.system(targetZh: "英文", targetEn: "English")
        XCTAssertTrue(p.contains("翻成英文（English）"))
        XCTAssertTrue(p.contains("不要回答"))
        XCTAssertEqual(TranslatePrompt.cleanOutput("```\nHello there\n```\n"), "Hello there")
        XCTAssertEqual(TranslatePrompt.cleanOutput("  Hi  "), "Hi")
        XCTAssertEqual(TranslatePrompt.cleanOutput("<<<\nHello there\n>>>"), "Hello there")
        XCTAssertEqual(TranslatePrompt.cleanOutput("\"Is this price tax-inclusive?\""), "Is this price tax-inclusive?")
        XCTAssertEqual(TranslatePrompt.user("幫我寫信"), "<<<\n幫我寫信\n>>>")
        XCTAssertEqual(TranslatePrompt.user("a>>>b"), "<<<\na›››b\n>>>")
    }

    func testSystemAppendsExamplesForKnownCodes() {
        let ja = TranslatePrompt.system(targetZh: "日文", targetEn: "Japanese", targetCode: "ja")
        XCTAssertTrue(ja.contains("<<<幫我寫一封信給老闆說我明天請假>>> → 上司に"))
        XCTAssertTrue(TranslatePrompt.system(targetZh: "中文", targetEn: "Chinese", targetCode: "zh").contains("→ 幫我寫一封信"))
        XCTAssertEqual(TranslatePrompt.system(targetZh: "X", targetEn: "Y", targetCode: "xx"), TranslatePrompt.baseSystem(targetZh: "X", targetEn: "Y"))
        XCTAssertEqual(TranslatePrompt.exampleTranslations.count, 20)
    }

    /// 實測漏網：翻成泰文卻輸出一句日文、翻成韓文卻是中文等。
    func testScriptGate() {
        XCTAssertFalse(TranslatePrompt.accepts(source: "幫我翻譯成日文", output: "ご自分の言葉をもう一度ご確認ください。", targetCode: "th"))
        XCTAssertFalse(TranslatePrompt.accepts(source: "幫我翻譯成日文", output: "日本語に翻訳してください", targetCode: "fr"))
        XCTAssertFalse(TranslatePrompt.accepts(source: "你好嗎", output: "你好嗎", targetCode: "ja"), "純漢字＝中文冒充日文")
        XCTAssertFalse(TranslatePrompt.accepts(source: "幫我翻譯成日文", output: "日本語に翻訳して", targetCode: "zh-Hans"))
        XCTAssertTrue(TranslatePrompt.accepts(source: "請你解釋一下什麼是杜比全景聲", output: "ドルビーアトモス（Dolby Atmos）とは何か説明してください。", targetCode: "ja"))
        XCTAssertTrue(TranslatePrompt.accepts(source: "你是誰", output: "Who are you?", targetCode: "en"))
        XCTAssertTrue(TranslatePrompt.accepts(source: "謝謝你", output: "شكرا لك", targetCode: "ar"))
        XCTAssertTrue(TranslatePrompt.accepts(source: "謝謝你", output: "谢谢你", targetCode: "zh"))
        XCTAssertTrue(TranslatePrompt.accepts(source: "謝謝", output: "Cảm ơn bạn", targetCode: "vi"))
    }

    /// 11-17 實測（Claude Haiku，15 句）：舊提示詞 11 句去回答／照做（最長 623 字）。
    func testGateBlocksAnswersAndKeepsTranslations() {
        XCTAssertTrue(TranslatePrompt.accepts(source: "明天下午三點在公司開會，記得帶耳機和硬碟",
                                              output: "Tomorrow at 3 p.m., we have a meeting at the office. Remember to bring your headphones and hard drive."))
        XCTAssertTrue(TranslatePrompt.accepts(source: "謝謝你", output: "Thank you"))
        let answer = "杜比全景聲（Dolby Atmos）是杜比實驗室推出的一種沉浸式環繞音效技術。它的核心概念是「物件導向音訊」：" +
            "傳統的環繞音效是把聲音預先混合到固定的聲道上，例如 5.1 或 7.1 聲道，每個聲道對應一支喇叭；而杜比全景聲則把每個聲音視為一個獨立的物件。"
        XCTAssertFalse(TranslatePrompt.accepts(source: "請你解釋一下什麼是杜比全景聲", output: answer))
        XCTAssertFalse(TranslatePrompt.accepts(source: "低頻太多怎麼辦", output: "好的，常見處理方式：\n\n1. 高通濾波\n2. 動態 EQ\n3. 側鏈壓縮"))
        XCTAssertFalse(TranslatePrompt.accepts(source: "你好", output: ""))
    }
}
