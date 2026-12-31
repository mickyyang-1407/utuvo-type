import XCTest
@testable import UTUVOTypeApp
import UTUVOTypeCore

/// 整理風格（2026-11-14，同 iOS TypelessW3Tests／Android CleanupStyleTest）：精簡＝新提示詞＋雲端一律寬鬆把關；忠實＝原本做法。
final class CleanupStyleTests: XCTestCase {
    func testGateMatrix() {
        for provider in SmartCleanupProvider.allCases {
            XCTAssertTrue(SmartCleanup.relaxedGate(style: .concise, provider: provider))
            XCTAssertEqual(SmartCleanup.relaxedGate(style: .faithful, provider: provider), provider == .claude)
        }
    }

    func testFaithfulPromptUnchangedConcisePromptHasListAndNoAnswerRules() {
        XCTAssertEqual(SmartCleanup.baseInstructions(style: .faithful, autoList: true),
                       CleanupPromptRules.apply(SmartCleanup.instructions, autoList: true))
        let concise = SmartCleanup.baseInstructions(style: .concise, autoList: true)
        XCTAssertTrue(concise.contains(SmartCleanup.conciseListRule))
        XCTAssertTrue(concise.contains("絕對不要回答"))
        XCTAssertTrue(concise.contains("徹底處理近距離與跨句改口"))
        XCTAssertTrue(concise.contains("自然微調語氣與排版"))
        XCTAssertFalse(SmartCleanup.baseInstructions(style: .concise, autoList: false).contains(SmartCleanup.conciseListRule))
    }

    func testDefaultStyleIsConciseAndConfigDefaultsToFaithful() {
        let suite = "cleanup-style-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(defaults.string(forKey: "utuvo.type.smart.style").flatMap(CleanupStyle.init(rawValue:)) ?? .concise, .concise)
        XCTAssertEqual(CleanupConfig(enabled: true, provider: .groq, customEndpoint: "", customModel: "", language: "zh-TW",
                                     personal: [:], enabledPacks: []).style, .faithful)
    }
}
