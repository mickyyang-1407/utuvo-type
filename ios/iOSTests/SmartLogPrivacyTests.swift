import XCTest
@testable import UTUVOTypeiOS

/// 智慧整理的紀錄只能留錯誤種類和代碼。描述、網址、查詢參數、檔案路徑都不能存下來。
final class SmartLogPrivacyTests: XCTestCase {
    private let defaults = UserDefaults(suiteName: "group.com.utuvo.type") ?? .standard
    private let marks = ["MARK-DESCRIPTION", "MARK-QUERY", "MARK-UNDERLYING", "MARK-DOMAIN"]
    private var saved: Any?

    override func setUp() {
        super.setUp()
        saved = defaults.object(forKey: SmartLog.key)
        defaults.removeObject(forKey: SmartLog.key)
    }

    override func tearDown() {
        if let saved { defaults.set(saved, forKey: SmartLog.key) } else { defaults.removeObject(forKey: SmartLog.key) }
        super.tearDown()
    }

    private func fakeError(domain: String, code: Int) -> NSError {
        let url = URL(string: "https://example.invalid/v1?token=MARK-QUERY")!
        return NSError(domain: domain, code: code, userInfo: [
            NSLocalizedDescriptionKey: "MARK-DESCRIPTION",
            NSURLErrorFailingURLErrorKey: url,
            NSURLErrorFailingURLStringErrorKey: url.absoluteString,
            NSUnderlyingErrorKey: NSError(domain: "MARK-DOMAIN", code: 7,
                                          userInfo: [NSLocalizedDescriptionKey: "MARK-UNDERLYING"])])
    }

    private func assertClean(_ value: Any?, _ message: String, line: UInt = #line) {
        let text = String(describing: value as Any)
        for mark in marks { XCTAssertFalse(text.contains(mark), "\(message)留下\(mark)：\(text)", line: line) }
        XCTAssertFalse(text.contains("example.invalid"), "\(message)留下網址：\(text)", line: line)
    }

    /// 走真的整理流程和真的存檔，不換掉log。
    private func storedAfterFailure(_ error: NSError) async throws -> [String: String] {
        defaults.removeObject(forKey: SmartLog.key)
        let config = SmartCleanup.Configuration(enabled: true, provider: .groq, endpoint: "https://example.invalid/v1",
                                                model: "fixture", key: "fixture")
        let result = await SmartCleanup.clean("今天下午開會。", language: "zh-TW", dictionary: [:],
                                              configuration: { config }, terms: { _ in [] },
                                              transport: { _ in throw error }, onDevice: nil)
        XCTAssertNil(result)
        for _ in 0..<100 where defaults.object(forKey: SmartLog.key) == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let entries = try XCTUnwrap(defaults.array(forKey: SmartLog.key) as? [[String: String]])
        return try XCTUnwrap(entries.last)
    }

    func testStoredFailureKeepsOnlyKindAndCode() async throws {
        let network = try await storedAfterFailure(fakeError(domain: NSURLErrorDomain, code: -1009))
        assertClean(network, "網路錯誤")
        XCTAssertEqual(network["outcome"], "NSURLErrorDomain(-1009)")
        assertLocalizedEquals("網路連線失敗", SmartLog.reason(network["outcome"] ?? ""))

        let unknown = try await storedAfterFailure(fakeError(domain: "MARK-DOMAIN", code: -5))
        assertClean(unknown, "不認得的錯誤")
        XCTAssertEqual(unknown["outcome"], "error(-5)")
    }

    private var legacy: [String: String] {
        let old = "\(fakeError(domain: NSURLErrorDomain, code: -1001))"
        return ["at": "2026-12-01T00:00:00Z", "ms": "12", "provider": "groq", "stage": "polish",
                "inputChars": "5", "outputChars": "0", "outcome": old, "detail": "MARK-DESCRIPTION"]
    }

    func testOldRecordsAreCleanedWhenRead() {
        defaults.set([legacy, ["outcome": "http(429)", "provider": "gemini", "at": "2026-12-02T00:00:00Z"]],
                     forKey: SmartLog.key)
        let entries = SmartLog.recentEntries()
        assertClean(entries, "讀取")
        assertClean(SmartLog.summary(entries), "彙總")
        XCTAssertEqual(entries.map { $0["outcome"] }, ["NSURLErrorDomain(-1001)", "http(429)"])
        XCTAssertEqual(entries.first?["ms"], "12")
    }

    func testOldRecordsAreCleanedOnDiskAtLaunch() async throws {
        defaults.set([legacy], forKey: SmartLog.key)
        SmartLog.cleanStored()
        for _ in 0..<100 where "\(defaults.array(forKey: SmartLog.key) ?? [])".contains("MARK") {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(defaults.array(forKey: SmartLog.key)?.count, 1)
        assertClean(defaults.object(forKey: SmartLog.key), "開App後的存檔")
    }

    func testSafeOutcomeKeepsCodesAndDropsEverythingElse() {
        for kept in ["ok", "delivered", "http(429)", "local:timeout", "raw-fallback", "NSURLErrorDomain(-1009)",
                     "delivery-skipped-field-changed", "local:candidate", "error(-5)"] {
            XCTAssertEqual(SmartLog.safeOutcome(kept), kept)
        }
        for dropped in ["MARK", "MARK(5)", "http(MARK)", "http(500) MARK", "local:MARK", "timeout MARK",
                        "decodingError(MARK)", ""] {
            XCTAssertFalse(SmartLog.safeOutcome(dropped).contains("MARK"), dropped)
        }
        XCTAssertEqual(SmartLog.safeOutcome("rateLimited(retryAfter: Optional(3.0))"), "rateLimited")
    }

    func testOldRecordsAreCleanedOnDiskByTheNextRecord() async throws {
        defaults.set([legacy], forKey: SmartLog.key)
        SmartLog.record(outcome: "delivered", start: Date(), input: "一二三", output: "一二")
        for _ in 0..<100 where defaults.array(forKey: SmartLog.key)?.count != 2 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(defaults.array(forKey: SmartLog.key)?.count, 2)
        assertClean(defaults.object(forKey: SmartLog.key), "存檔")
    }
}
