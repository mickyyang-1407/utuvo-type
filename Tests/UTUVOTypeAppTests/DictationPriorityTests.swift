import XCTest
import UTUVOTypeCore
@testable import UTUVOTypeApp

@MainActor
final class DictationPriorityTests: XCTestCase {
    func testEditsAndCursorWinBeforeProviderLimit() async throws {
        let isolation = try IsolatedContext.make(); defer { isolation.tearDown() }
        let prefs = AppPreferences(isolation: isolation)
        let entries = Dictionary(uniqueKeysWithValues: (0..<120).map { ("A\($0)", "") })
        prefs.dictionaryJSON = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        prefs.enabledVocabularyPackIDs = ["audio"]
        prefs.includeSurroundingContext = true
        let model = AppModel(preferences: prefs)
        model.captureContext = { _, _ in
            LimitedAppContext(surroundingText: "PRIVATE 討論 pro tools", windowTitle: "UTUVO Type")
        }
        let learned = prefs.learn(fromEdits: [.init(from: "練係", to: "聯繫")])
        model.prepareDictation(mode: .smart)
        let hints = model.asrHints(limit: 80)
        XCTAssertEqual(hints.count, 80)
        XCTAssertEqual(Array(hints.prefix(3)), ["聯繫", "Pro Tools", "UTUVO Type"])
        XCTAssertFalse(hints.contains("練係"))
        let prompt = WhisperAudio.groqPrompt(originalLanguage: "zh-TW", hotwords: hints)
        XCTAssertTrue(prompt.contains("聯繫、Pro Tools"))
        XCTAssertFalse(prompt.contains("PRIVATE"))
        let req = try GeminiTranscribe.request(key: "fake", audio: Data(), mimeType: "audio/wav", language: "zh-TW", hotwords: hints)
        let body = String(decoding: try XCTUnwrap(req.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("Pro Tools"))
        XCTAssertFalse(body.contains("PRIVATE"))
        prefs.undoLearned(learned.added)
        XCTAssertFalse(model.asrHints(limit: 80).contains("聯繫"))
        prefs.includeSurroundingContext = false
        XCTAssertFalse(model.asrHints(limit: 80).contains("Pro Tools"))
        prefs.includeSurroundingContext = true
        for ctx in [LimitedAppContext(surroundingText: "Pro Tools", contextBlocked: true),
                    LimitedAppContext(focusedFieldRole: "AXSecureTextField", windowTitle: "Pro Tools"),
                    LimitedAppContext()] {
            model.captureContext = { _, _ in ctx }
            model.prepareDictation(mode: .smart)
            XCTAssertFalse(model.asrHints(limit: 80).contains("Pro Tools"))
        }
    }

    func testBoundariesRecencyExclusionsAndDistance() async {
        var state = DictionarySync()
        for i in 0...4 { state.set("wrong\(i)", "right\(i)", at: Double(i), origin: .auto) }
        state.set("old", "old", at: 1, origin: .auto)
        state.remove("wrong4", at: 6)
        let packs = ["AI", "Pro", "Pro Tools", "Gemini", "Typeless", "DOMI"]
        let words = DictationPriority.terms(dictionary: state, packs: packs,
            before: "DOMI" + String(repeating: " ", count: 510) + "mail Project Typeless 今天用Gemini",
            after: " Pro Tools", now: 10)
        XCTAssertEqual(words, ["right3", "right2", "old", "Gemini", "Pro Tools", "Pro"])
        XCTAssertTrue(DictationPriority.terms(dictionary: state, packs: packs, now: 700_000).isEmpty)
    }
}
