import XCTest
@testable import UTUVOTypeiOS

/// 真 API 對打（沒有 key 就跳過）：同一批真人錄音逐字稿，走 App 裡同一條雲端整理＋把關，比「精簡」與「忠實」。
/// `TEST_RUNNER_LIVE_CLAUDE_KEY`、`TEST_RUNNER_LIVE_BENCH_IN`（{id: 逐字稿} JSON）、`TEST_RUNNER_LIVE_BENCH_OUT`（結果 JSON）。
final class LiveCleanupStyleBench: XCTestCase {
    func testConciseVersusFaithful() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["LIVE_CLAUDE_KEY"], !key.isEmpty,
              let input = env["LIVE_BENCH_IN"], let output = env["LIVE_BENCH_OUT"] else { throw XCTSkip("no live key") }
        var cases = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        // `TEST_RUNNER_LIVE_BENCH_ONLY=qt01,qt04`：只跑這幾句。
        if let only = env["LIVE_BENCH_ONLY"], !only.isEmpty {
            let keep = Set(only.split(separator: ",").map(String.init))
            cases = cases.filter { keep.contains($0.key) }
        }
        let provider = SmartCleanup.Provider.claude
        var rows: [[String: String]] = []
        for style in [SmartCleanup.Style.concise, .faithful] {
            let config = SmartCleanup.Configuration(enabled: true, provider: provider, endpoint: provider.endpoint,
                                                    model: provider.defaultModel, key: key, style: style)
            let ids = cases.keys.sorted()
            let results = await withTaskGroup(of: [String: String].self) { group in
                var out: [[String: String]] = []
                var next = 0
                func add() {
                    guard next < ids.count else { return }
                    let id = ids[next]; next += 1
                    let text = cases[id]!
                    group.addTask {
                        let start = Date()
                        let outcome = OutcomeBox()
                        let cleaned = await SmartCleanup.clean(text, language: "zh-TW", timeout: 20, dictionary: [:],
                                                               configuration: { config }, terms: { _ in [] }, onDevice: nil,
                                                               log: { o, _, _, _ in outcome.set(o) },
                                                               onRejected: { outcome.set("rejected: " + $0) })
                        let ms = String(Int(Date().timeIntervalSince(start) * 1000))
                        // 被擋的那句再要一次原始輸出，看模型到底回了什麼（不經把關）。
                        var raw = ""
                        if cleaned == nil {
                            raw = (try? await SmartCleanup.complete(system: SmartCleanup.systemPrompt(hints: [], context: .init(), style: style),
                                                                    user: SmartCleanup.transcriptMessage(text),
                                                                    provider: provider, key: key)) ?? "(error)"
                        }
                        return ["id": id, "style": style.rawValue, "ms": ms,
                                "accepted": cleaned == nil ? "no" : "yes", "outcome": outcome.value, "out": cleaned ?? "", "raw": raw]
                    }
                }
                for _ in 0..<4 { add() }
                while let row = await group.next() { out.append(row); add() }
                return out
            }
            rows += results
            let ok = results.filter { $0["accepted"] == "yes" }.count
            print("LIVEBENCH|\(style.rawValue)|accepted=\(ok)/\(results.count)")
        }
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output))
    }
}

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock(); private var v = ""
    /// 留最詳細的那一則（「rejected: 原因」比單純的 "rejected" 長）。
    func set(_ s: String) { lock.lock(); if s.count > v.count { v = s }; lock.unlock() }
    var value: String { lock.lock(); defer { lock.unlock() }; return v }
}
