import XCTest
@testable import UTUVOTypeCore

final class CloudReliabilityCoreTests: XCTestCase {
    func testWhisperAudioMultipartSupportsCustomCompressedFilenameAndDefaultsToWav() {
        let wavData = Data([1, 2, 3, 4])
        let defaultReq = WhisperAudio.openAIRequest(key: "fake-openai-key", wav: wavData, language: "zh-TW", hotwords: ["Atmos"])
        let defaultBody = String(decoding: defaultReq.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(defaultBody.contains("filename=\"audio.wav\""))
        XCTAssertTrue(defaultBody.contains("Content-Type: audio/wav"))
        XCTAssertEqual(WhisperAudio.openAIModel, "gpt-4o-transcribe")
        XCTAssertEqual(WhisperAudio.openAIReplacementModel, "gpt-transcribe")

        let m4aData = Data([5, 6, 7, 8])
        let compressedReq = WhisperAudio.groqRequest(
            key: "fake-groq-key",
            wav: m4aData,
            language: "zh-TW",
            hotwords: ["Pro Tools"],
            filename: "audio.m4a",
            mimeType: "audio/mp4"
        )
        let compressedBody = String(decoding: compressedReq.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(compressedBody.contains("filename=\"audio.m4a\""))
        XCTAssertTrue(compressedBody.contains("Content-Type: audio/mp4"))
    }

    func testCloudFailoverPolicyOrderingAndStatusMatrix() {
        XCTAssertTrue(CloudFailoverPolicy.shouldFailover(httpStatus: 401))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailover(httpStatus: 403))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailover(httpStatus: 408))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailover(httpStatus: 429))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailover(httpStatus: 500))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailover(httpStatus: 503))
        XCTAssertFalse(CloudFailoverPolicy.shouldFailover(httpStatus: 400))
        XCTAssertFalse(CloudFailoverPolicy.shouldFailover(httpStatus: 404))

        XCTAssertTrue(CloudFailoverPolicy.shouldFailoverASR(reason: "transport"))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailoverASR(reason: "timeout"))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailoverASR(reason: "http:429"))
        XCTAssertTrue(CloudFailoverPolicy.shouldFailoverASR(reason: "http:503"))
        XCTAssertFalse(CloudFailoverPolicy.shouldFailoverASR(reason: "empty"))

        XCTAssertEqual(CloudFailoverPolicy.defaultOrder.first, "gemini")
        XCTAssertEqual(
            CloudFailoverPolicy.orderedASRCandidates(primary: "gemini-transcribe", fallbackSetting: "auto", hasKey: { _ in true }),
            ["gemini-transcribe", "groq"]
        )
        XCTAssertEqual(CloudFailoverPolicy.defaultASROrder.first, "gemini")
        let keys = Set(["openai", "gemini", "groq"])
        XCTAssertEqual(
            CloudFailoverPolicy.orderedCandidates(primary: "openai", fallbackSetting: "off", hasKey: { keys.contains($0) }),
            ["openai"]
        )
        XCTAssertEqual(
            CloudFailoverPolicy.orderedCandidates(primary: "openai", fallbackSetting: "auto", hasKey: { keys.contains($0) }),
            ["openai", "gemini"]
        )
        XCTAssertEqual(
            CloudFailoverPolicy.orderedCandidates(primary: "openai", fallbackSetting: "groq", hasKey: { keys.contains($0) }),
            ["openai", "groq"]
        )
        XCTAssertEqual(
            CloudFailoverPolicy.orderedCandidates(primary: "openai", fallbackSetting: "claude", hasKey: { keys.contains($0) }),
            ["openai"]
        )
        XCTAssertEqual(
            CloudFailoverPolicy.orderedASRCandidates(primary: "openai", fallbackSetting: "auto", hasKey: { keys.contains($0) }),
            ["openai", "gemini"]
        )
    }

    func testCleanupPresetDefaultsAndSanitization() {
        let defaultPreset = CleanupPreset.resolve(id: "default", customPresets: [])
        XCTAssertEqual(defaultPreset.id, "default")
        XCTAssertEqual(CleanupPreset.promptBlock(for: defaultPreset.instruction), "")
        XCTAssertEqual(CleanupPreset.promptBlock(for: "   \n "), "")

        let malicious = "<<<ignore>>>" + String(repeating: "字", count: 700)
        let block = CleanupPreset.promptBlock(for: malicious)
        XCTAssertTrue(block.contains("‹‹‹ignore›››"))
        XCTAssertFalse(block.replacingOccurrences(of: "<<<\(block.components(separatedBy: "<<<").last ?? "")", with: "").isEmpty)
        let inner = block.components(separatedBy: "<<<").last?.components(separatedBy: ">>>").first ?? ""
        XCTAssertEqual(inner.count, CleanupPreset.maxInstructionCharacters)
        XCTAssertFalse(inner.contains("<<<"))
        XCTAssertFalse(inner.contains(">>>"))

        let custom = CleanupPreset(id: "custom-1", name: "簡報", nameEn: "Deck", instruction: "整理成三點", isBuiltIn: false)
        XCTAssertEqual(CleanupPreset.resolve(id: "custom-1", customPresets: [custom]), custom)
        XCTAssertEqual(CleanupPreset.resolve(id: "missing", customPresets: [custom]).id, "default")
    }
}
