import XCTest
@testable import UTUVOTypeCore

final class CleanupFastPathTests: XCTestCase {
    func testCleanPunctuatedSentenceIsAlreadyFinal() {
        XCTAssertTrue(CleanupFastPath.alreadyFinal("潘老師你好，門禁卡我放在櫃檯，麻煩你收一下。"))
        XCTAssertFalse(CleanupFastPath.alreadyFinal("潘老師你好，門禁卡我放在櫃檯，麻煩你收一下。", hasCustomPreset: true))
    }

    func testMissingTerminalPunctuationIsNotFinal() {
        XCTAssertFalse(CleanupFastPath.alreadyFinal("潘老師你好，門禁卡我放在櫃檯"))
    }

    func testFillerBlocksFastPath() {
        XCTAssertFalse(CleanupFastPath.alreadyFinal("呃，明天下午開會。"))
        XCTAssertFalse(CleanupFastPath.alreadyFinal("um, let us meet tomorrow."))
    }

    func testSelfCorrectionBlocksFastPath() {
        XCTAssertFalse(CleanupFastPath.alreadyFinal("明天三點，不對，三點半開會。"))
        XCTAssertFalse(CleanupFastPath.alreadyFinal("幫我轉給小明，不是，是小華。"))
        XCTAssertFalse(CleanupFastPath.alreadyFinal("約明天，不是喔，是後天。"))
    }

    func testOrdinaryNegationStillUsesFastPath() {
        XCTAssertTrue(CleanupFastPath.alreadyFinal("這不是我的東西，麻煩再確認一下。"))
    }

    func testListCueBlocksFastPath() {
        XCTAssertFalse(CleanupFastPath.alreadyFinal("第一先訂停車，然後線上報到。"))
    }

    func testChineseTimeNeedsFormatting() {
        XCTAssertFalse(CleanupFastPath.alreadyFinal("這週五下午三點開會。"))
    }

    func testArabicDigitsNeedFormatting() {
        XCTAssertFalse(CleanupFastPath.alreadyFinal("金額是 12 塊。"))
    }

    func testLongSentenceIsNotFastPath() {
        let long = String(repeating: "這是一段很長的句子，", count: 6) + "結束。"
        XCTAssertFalse(CleanupFastPath.alreadyFinal(long))
    }

    func testMarkdownBlocksFastPath() {
        XCTAssertFalse(CleanupFastPath.alreadyFinal("- 買牛奶。"))
    }
}
