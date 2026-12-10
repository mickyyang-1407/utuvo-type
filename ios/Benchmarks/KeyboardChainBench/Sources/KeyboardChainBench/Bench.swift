import Foundation
@preconcurrency import AVFAudio
import Speech
import UTUVOTypeCore

/// 鍵盤整條流程量測（沒有自備 key 的使用者＝現在的預設）。每一步都呼叫產品原始碼，順序照 KeyboardVoiceHost／鍵盤：
///   s0  辨識定稿（SpeechEngine.start → AnalyzerSpeechStream，含 TraditionalFixer／站名救援）
///   s1  停頓補標點（SilenceDetector＋PausePunctuator＋PunctuationGuard；音量由 LevelLog 從同一批 buffer 算）
///   pasted  鍵盤貼出（TextPipeline：台灣用語、字典、英文專名、數字）；AIPunctuator 在產品是關的（refineEnabled=false），不跑
///   final   背景整理後替換（SmartCleanup.refine：Apple Intelligence 整理＋同一道把關，失敗退同音校正；有換才再過 TextPipeline）
/// 音訊照實際速度餵（每 1024/48k 秒一塊），延遲才是「放開 → 出字」的真實值。
/// 不讀寫 Keychain、不寫 App Group 偏好：key 當作沒有、字典與紀錄都用注入的。
@main
struct Bench {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "replay-pasted" {
            try replayPasted(Array(CommandLine.arguments.dropFirst(2)))
            return
        }
        if CommandLine.arguments.dropFirst().first == "by-voice" {
            try byVoice(Array(CommandLine.arguments.dropFirst(2)))
            return
        }
        if CommandLine.arguments.dropFirst().first == "probe-cloud" {
            try await CloudMode.probe(Array(CommandLine.arguments.dropFirst(2)))
            return
        }
        if CommandLine.arguments.dropFirst().first == "probe-cleanup" {
            try await probeCleanup(Array(CommandLine.arguments.dropFirst(2)))
            return
        }
        let opts = try Options.parse(CommandLine.arguments.dropFirst())
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: opts.manifest))
        let clips = try Self.clipList(opts, manifest)
        let smart = OnDeviceAssistant.onDeviceAvailable
        let cloud = try opts.cloud.map { name -> (SmartCleanup.Provider, String) in
            let provider = try CloudMode.provider(name)
            return (provider, try CloudMode.key(for: provider))
        }
        print("clips \(clips.count)｜Apple Intelligence \(smart ? "可用" : "不可用")｜雲端辨識 \(cloud?.0.rawValue ?? "關")｜conditions \(opts.conditions.joined(separator: ","))｜realtime \(opts.realtime)")
        var rows: [Row] = (try? JSONDecoder().decode([Row].self, from: Data(contentsOf: opts.out))) ?? []
        for condition in opts.conditions {
            let dictionary: [String: String] = condition == "C1"
                ? Dictionary(uniqueKeysWithValues: manifest.dictionary.map { ($0, "") })   // 設定頁「詞彙」模式：只記詞、不替換
                : [:]
            for clip in clips where !rows.contains(where: { $0.condition == condition && $0.file == clip.lastPathComponent }) {
                let row = try await Self.run(clip: clip, condition: condition, dictionary: dictionary, smart: smart, realtime: opts.realtime, cloud: cloud)
                rows.append(row)
                print("\(condition) \(row.file) 出字 \(fmt(row.tFinal))s\(row.cloudOutcome.map { " 雲端 \(fmt(row.tCloud ?? 0))s [\($0)]" } ?? "") 整理 \(fmt(row.tCleanup))s [\(row.cleanupOutcome)]\n  s0 \(row.s0)\n  貼 \(row.pasted)\n  終 \(row.final)")
                try Self.save(rows, to: opts.out)
            }
        }
        let report = Report.make(rows: rows, manifest: manifest)
        print(report.markdown)
        try report.markdown.write(to: opts.out.deletingPathExtension().appendingPathExtension("md"), atomically: true, encoding: .utf8)
    }

    static func fmt(_ x: Double) -> String { String(format: "%.2f", x) }

    static func clipList(_ opts: Options, _ manifest: Manifest) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: opts.clips, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" && Reference.forFile($0.lastPathComponent, manifest) != nil }
            .filter { url in opts.only.isEmpty || opts.only.contains { url.lastPathComponent.hasPrefix($0) } }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func save(_ rows: [Row], to url: URL) throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(rows).write(to: url)
    }

    // MARK: - 一段錄音走完整條流程

    @MainActor
    static func run(clip: URL, condition: String, dictionary: [String: String], smart: Bool, realtime: Bool,
                    cloud: (SmartCleanup.Provider, String)? = nil) async throws -> Row {
        let language = "zh-TW"
        // 產品：個人字典（詞與輸出）＋聯絡人詞彙 → SpeechEngine.unifiedHints（Mac 沒有鍵盤讀到的聯絡人，只有字典）
        var personal: [String] = []
        for (k, v) in dictionary { for term in [v, k] where !term.isEmpty && !personal.contains(term) { personal.append(term) } }
        if smart { OnDeviceCleanup.prewarm() }   // 產品：開始錄音就 SmartCleanup.warmUp()（沒 key＝裝置端預熱）

        let collector = Collector()
        guard let stream = await SpeechEngine.start(language: language, legacy: SFSpeechRecognizer(locale: Locale(identifier: language)),
                                                    onDevice: true, contextualStrings: personal,
                                                    onResult: { text, isFinal, code, message, tokens in
                                                        collector.handle(text, isFinal, code, message, tokens)
                                                    }) else {
            throw BenchError.noEngine
        }
        let levels = LevelLog()
        let file = try AVAudioFile(forReading: clip)
        let format = file.processingFormat
        let chunk = AVAudioFrameCount((format.sampleRate * 1024 / 48_000).rounded())
        let start = ContinuousClock.now
        var fed: Double = 0
        while file.framePosition < file.length {
            let n = min(chunk, AVAudioFrameCount(file.length - file.framePosition))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { break }
            try file.read(into: buffer, frameCount: n)
            stream.append(buffer)
            levels.record(buffer)
            fed += Double(buffer.frameLength) / format.sampleRate
            if realtime { try await ContinuousClock().sleep(until: start.advanced(by: .seconds(fed))) }
        }
        let released = ContinuousClock.now
        stream.endAudio()
        await collector.wait(timeout: .seconds(30))
        let tFinal = seconds(released.duration(to: .now))
        let s0 = collector.text ?? ""

        // KeyboardVoiceHost.ingest：停頓補標點（片段拼不回原文就用原樣）
        let silences = SilenceDetector.intervals(levels.snapshot)
        let paused = collector.tokens.isEmpty ? s0 : PausePunctuator.punctuate(collector.tokens, silences: silences)
        let apple = PunctuationGuard.preservesText(original: s0, candidate: paused) ? paused : s0

        // KeyboardVoiceHost 的 .cloud 分支：整段錄音送雲端重辨識，拿回來的取代 Apple 的定稿；失敗用 Apple 的（同一份熱詞來源與逾時）。
        var cloudResult: CloudMode.Result?
        if let (provider, key) = cloud {
            cloudResult = try await CloudMode.run(clip, language: language, personal: personal, provider: provider, key: key)
        }
        let base = cloudResult?.text ?? apple

        // 鍵盤 finish：TextPipeline（ToneHint／單行只動標點與換行，這裡不套）
        let pipeline = TextPipeline(dictionary: dictionary, latinTerms: VocabularyPacks.latinTermsForFixer(dictionary: dictionary))
        let pasted = pipeline.clean(base).output

        // KeyboardVoiceHost.deliverFinal：背景整理（沒 key＝Apple Intelligence；失敗退同音校正），4 秒預算
        var cleanup: String?
        var outcome = "skipped"
        var tCleanup = 0.0
        let rejectionReasons = StringListBox()
        let fallbackAttempts = StringListBox()
        let log = OutcomeBox()
        if smart || (HomophoneCorrector.applies(to: language) && HomophoneCorrector.isAvailable && base.count >= HomophoneCorrector.minimumLength) {
            let validation = pipeline.clean(base).output
            // 診斷用：CHAIN_BUDGET=秒數可覆寫；預設沿用產品按字數計算的 4–10 秒預算。
            let budgetSeconds = ProcessInfo.processInfo.environment["CHAIN_BUDGET"].flatMap(Double.init)
                ?? SmartCleanup.backgroundBudgetSeconds(for: base)
            let budget = CleanupBudget(seconds: budgetSeconds)
            let t0 = ContinuousClock.now
            cleanup = await SmartCleanup.refine(base, fallbackText: base, language: language, smart: smart, budget: budget,
                                                validationSource: validation, context: .init(),
                                                cleanup: { value, lang, limit in
                await SmartCleanup.clean(value, language: lang, budget: limit, validationSource: validation, context: .init(),
                                         configuration: { .init(enabled: true, provider: .gemini, endpoint: SmartCleanup.Provider.gemini.endpoint,
                                                                model: SmartCleanup.Provider.gemini.defaultModel, key: "") },
                                         terms: { VocabularyPacks.termsForCleanup(text: $0, dictionary: dictionary) },
                                         log: { result, _, _, _ in log.set(result) },
                                         onRejected: { reason in rejectionReasons.append(reason) })
            },
                                                fallback: { value, limit in
                let corrected = await HomophoneCorrector.correct(value, budget: limit)
                fallbackAttempts.append(corrected == value ? "同音校正：未改變" : "同音校正：已修正")
                return corrected
            })
            tCleanup = seconds(t0.duration(to: .now))
            let smartResult = log.value ?? (smart ? "none" : "off")
            if cleanup == nil { outcome = "nil(\(smartResult))" }
            else if smartResult == "ok" { outcome = cleanup == base ? "ok-same" : "ok" }
            else { outcome = cleanup == base ? "homophone-same(\(smartResult))" : "homophone(\(smartResult))" }
        }
        // 鍵盤 applyCorrectionIfReady：有換才替換，替換的也過 TextPipeline
        let final = (cleanup.map { $0 != base } ?? false) ? pipeline.clean(cleanup!).output : pasted
        var cleanupAttempts = fallbackAttempts.values
        if smart { cleanupAttempts.insert("主要整理：\(log.value ?? "none")", at: 0) }
        return Row(condition: condition, file: clip.lastPathComponent, audioSeconds: Double(file.length) / format.sampleRate,
                   engine: stream.engineName, s0: s0, s1: apple, pasted: pasted, cleanup: cleanup, cleanupOutcome: outcome,
                   cleanupRejectReason: FlexibleStringArray(rejectionReasons.values), cleanupAttempts: cleanupAttempts,
                   final: final, tFinal: tFinal, tCleanup: tCleanup, error: collector.error,
                   cloud: cloudResult?.text, cloudOutcome: cloudResult?.outcome, tCloud: cloudResult?.seconds)
    }

    /// 探針：不設上限，直接量裝置端整理（同一份 system prompt／user 格式）每段要多久、輸出什麼、把關過不過。
    /// 用法：KeyboardChainBench probe-cleanup [次數] 文字...
    static func probeCleanup(_ args: [String]) async throws {
        guard let complete = OnDeviceCleanup.completion else { print("Apple Intelligence 不可用"); return }
        let repeats = Int(args.first ?? "") ?? 1
        let texts = Array(args.dropFirst(Int(args.first ?? "") == nil ? 0 : 1))
        let t0 = ContinuousClock.now
        OnDeviceCleanup.prewarm()
        print("prewarm 呼叫 \(fmt(seconds(t0.duration(to: .now))))s")
        // PROBE_PRIORITY=utility：跟產品 CleanupBudget.run 一樣在 .utility 的 detached task 裡跑。
        let utility = ProcessInfo.processInfo.environment["PROBE_PRIORITY"] == "utility"
        print("priority \(utility ? "utility（同產品）" : "預設")")
        for text in texts {
            let hints = Array(VocabularyPacks.termsForCleanup(text: text, dictionary: [:]).prefix(40))
            let system = SmartCleanup.systemPrompt(hints: hints, context: .init())
            for i in 1...repeats {
                let t = ContinuousClock.now
                do {
                    let user = "逐字稿：\n<<<\n\(text)\n>>>"
                    let out = utility
                        ? try await Task.detached(priority: .utility) { try await complete(system, user) }.value
                        : try await complete(system, user)
                    let pass = SmartCleanup.accepts(original: text, cleaned: out)
                    print("#\(i) \(fmt(seconds(t.duration(to: .now))))s 把關\(pass ? "過" : "擋") system \(system.count) 字｜\(out)")
                } catch {
                    print("#\(i) \(fmt(seconds(t.duration(to: .now))))s 錯誤 \(error)")
                }
            }
        }
    }

    /// 重播：拿既有結果的 s1（停頓補標點後），用「目前這份」原始碼重算貼出與報表；辨識不重跑，差異只來自貼出這一步的程式碼。
    /// 用法：KeyboardChainBench replay-pasted <舊結果.json> <新結果.json>
    static func replayPasted(_ args: [String]) throws {
        let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: packageDir.appendingPathComponent("manifest.json")))
        let rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: URL(fileURLWithPath: args[0])))
        let replayed = rows.map { r -> Row in
            let dictionary: [String: String] = r.condition == "C1" ? Dictionary(uniqueKeysWithValues: manifest.dictionary.map { ($0, "") }) : [:]
            let pipeline = TextPipeline(dictionary: dictionary, latinTerms: VocabularyPacks.latinTermsForFixer(dictionary: dictionary))
            let pasted = pipeline.clean(r.s1).output
            return Row(condition: r.condition, file: r.file, audioSeconds: r.audioSeconds, engine: r.engine, s0: r.s0, s1: r.s1,
                       pasted: pasted, cleanup: r.cleanup, cleanupOutcome: r.cleanupOutcome,
                       cleanupRejectReason: r.cleanupRejectReason, cleanupAttempts: r.cleanupAttempts, final: r.final,
                       tFinal: r.tFinal, tCleanup: r.tCleanup, error: r.error,
                       cloud: r.cloud, cloudOutcome: r.cloudOutcome, tCloud: r.tCloud)
        }
        try save(replayed, to: URL(fileURLWithPath: args[1]))
        for (old, new) in zip(rows, replayed) where old.pasted != new.pasted { print("\(new.condition) \(new.file)\n  舊 \(old.pasted)\n  新 \(new.pasted)") }
        print(Report.make(rows: replayed, manifest: manifest).markdown)
    }

    /// 按聲音拆開的短句字錯率／專有名詞（同一套 Score）。用法：KeyboardChainBench by-voice <結果.json>...
    static func byVoice(_ files: [String]) throws {
        let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: packageDir.appendingPathComponent("manifest.json")))
        var md = "| 結果檔 | 情境 | 聲音 | 階段 | 字錯率 | 專有名詞 |\n|---|---|---|---|---:|---:|\n"
        for f in files {
            let rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: URL(fileURLWithPath: f)))
            let name = URL(fileURLWithPath: f).deletingPathExtension().lastPathComponent
            let voices = Array(Set(rows.filter { $0.file.hasPrefix("s") }.compactMap { $0.file.split(separator: "_").last.map { String($0.split(separator: ".")[0]) } })).sorted()
            for condition in Array(Set(rows.map(\.condition))).sorted() {
                for voice in voices {
                    let rs = rows.filter { $0.condition == condition && $0.file.hasPrefix("s") && $0.file.hasSuffix("_\(voice).wav") }
                    var stages: [(String, (Row) -> String)] = [("s0 辨識", { $0.s0 })]
                    if rs.contains(where: { $0.cloudOutcome != nil }) { stages.append(("雲端辨識", { $0.cloud ?? $0.s1 })) }
                    stages += [("貼出", { $0.pasted })]
                    for (stage, text) in stages {
                        var e = 0, n = 0, th = 0, tt = 0
                        for r in rs {
                            guard let ref = Reference.forFile(r.file, manifest) else { continue }
                            let (ee, nn) = Score.errors(text(r), ref); e += ee; n += nn
                            for term in manifest.terms where Score.contains(ref.verbatim, term) { tt += 1; if Score.contains(text(r), term) { th += 1 } }
                        }
                        md += "| \(name) | \(condition) | \(voice) | \(stage) | \(String(format: "%.1f%%", 100 * Double(e) / Double(max(n, 1)))) | \(th)/\(tt) |\n"
                    }
                }
            }
        }
        print(md)
    }

    static func seconds(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}

enum BenchError: Error { case noEngine, badArgs(String) }

/// 收辨識回呼（主執行緒）：定稿或出錯就放行；逾時也放行，免得一段卡住整批。
@MainActor
final class Collector {
    var text: String?
    var tokens: [TimedToken] = []
    var error: String?
    private var done = false
    private var continuation: CheckedContinuation<Void, Never>?

    func handle(_ text: String?, _ isFinal: Bool, _ code: Int?, _ message: String?, _ tokens: [TimedToken]) {
        if let text { self.text = text }
        if isFinal { self.tokens = tokens; finish() }
        else if let code { error = message ?? "error \(code)"; finish() }
    }

    func finish() {
        guard !done else { return }
        done = true
        continuation?.resume()
        continuation = nil
    }

    func wait(timeout: Duration) async {
        if done { return }
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            if !self.done { self.error = "timeout"; self.finish() }
        }
        await withCheckedContinuation { continuation = $0 }
    }
}

final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ v: String) { lock.lock(); stored = v; lock.unlock() }
}

final class StringListBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var values: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    func append(_ value: String) { lock.lock(); stored.append(value); lock.unlock() }
}

/// Reads previous bench files where `cleanupRejectReason` was a single string; new output is an array.
struct FlexibleStringArray: Codable {
    let values: [String]

    init(_ values: [String]) { self.values = values }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let values = try? container.decode([String].self) {
            self.values = values
        } else if let value = try? container.decode(String.self) {
            self.values = [value]
        } else if container.decodeNil() {
            self.values = []
        } else {
            throw DecodingError.typeMismatch(
                [String].self,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected a string or string array")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for value in values { try container.encode(value) }
    }
}

struct Row: Codable {
    let condition: String
    let file: String
    let audioSeconds: Double
    let engine: String
    let s0: String
    let s1: String
    let pasted: String
    let cleanup: String?
    let cleanupOutcome: String
    var cleanupRejectReason: FlexibleStringArray? = nil
    var cleanupAttempts: [String]? = nil
    let final: String
    let tFinal: Double
    let tCleanup: Double
    let error: String?
    // 雲端辨識模式才有（舊結果檔沒有這三欄，解碼成 nil）。s1 永遠是 Apple 的（停頓補標點後），cloud 是雲端回來的原文。
    var cloud: String? = nil
    var cloudOutcome: String? = nil
    var tCloud: Double? = nil
}

struct Options {
    var clips: URL
    var out: URL
    var manifest: URL
    var conditions = ["C0", "C1"]
    var only: [String] = []
    var realtime = true
    var cloud: String?

    static func parse(_ args: ArraySlice<String>) throws -> Options {
        var dict: [String: String] = [:]
        var it = args.makeIterator()
        var flags: Set<String> = []
        while let a = it.next() {
            if a == "--fast" { flags.insert(a); continue }
            guard a.hasPrefix("--"), let v = it.next() else { throw BenchError.badArgs(a) }
            dict[String(a.dropFirst(2))] = v
        }
        guard let clips = dict["clips"], let out = dict["out"] else {
            throw BenchError.badArgs("用法：KeyboardChainBench --clips <資料夾> --out <結果.json> [--conditions C0,C1] [--only s1_,m] [--fast] [--cloud groq|gemini|dashscope]")
        }
        let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var o = Options(clips: URL(fileURLWithPath: clips), out: URL(fileURLWithPath: out),
                        manifest: dict["manifest"].map { URL(fileURLWithPath: $0) } ?? packageDir.appendingPathComponent("manifest.json"))
        if let c = dict["conditions"] { o.conditions = c.split(separator: ",").map(String.init) }
        if let only = dict["only"] { o.only = only.split(separator: ",").map(String.init) }
        o.realtime = !flags.contains("--fast")
        o.cloud = dict["cloud"]
        return o
    }
}

// MARK: - 參考答案與評分

struct Manifest: Codable {
    struct Sentence: Codable { let id: Int; let verbatim: String; let accept: [String]; let keywords: [String] }
    let terms: [String]
    let dictionary: [String]
    let sentences: [Sentence]
    let multi: [String: [Int]]
}

struct Reference {
    let variants: [String]
    let verbatim: String
    let keywords: [String]

    /// s{n}_{聲音}.wav → 第 n 句；m{k}.wav → manifest.multi 那幾句接起來（每句的寫法任選組合）。
    static func forFile(_ name: String, _ m: Manifest) -> Reference? {
        let stem = String(name.split(separator: ".")[0])
        let ids: [Int]
        if let multi = m.multi[stem] { ids = multi }
        else if stem.hasPrefix("s"), let n = Int(stem.dropFirst().split(separator: "_")[0]) { ids = [n] }
        else { return nil }
        let parts = ids.compactMap { id in m.sentences.first { $0.id == id } }
        guard parts.count == ids.count else { return nil }
        var combos = [""]
        for p in parts { combos = combos.flatMap { prefix in ([p.verbatim] + p.accept).map { prefix + $0 } } }
        return Reference(variants: combos, verbatim: parts.map(\.verbatim).joined(), keywords: parts.flatMap(\.keywords))
    }
}

enum Score {
    /// 兩邊都轉簡體、小寫、去標點與空白（與 2026-09-24 研究的評分同一種正規化：OpenCC／ICU 都是把兩邊轉成同一套字）。
    static func norm(_ s: String) -> [Character] {
        let t = (s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s).lowercased()
        return t.filter { $0.isLetter || $0.isNumber }.map { $0 }
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count), cur = prev
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    /// 取最接近的一種寫法：(錯字數, 參考字數)。
    static func errors(_ hyp: String, _ ref: Reference) -> (Int, Int) {
        let h = norm(hyp)
        var best: (Int, Int) = (0, 0)
        var bestRate = Double.infinity
        for v in ref.variants {
            let r = norm(v)
            let e = distance(r, h)
            let rate = Double(e) / Double(max(r.count, 1))
            if rate < bestRate { bestRate = rate; best = (e, r.count) }
        }
        return best
    }

    static func contains(_ hyp: String, _ term: String) -> Bool { String(norm(hyp)).contains(String(norm(term))) }
}

struct Report {
    let markdown: String

    static func make(rows: [Row], manifest: Manifest) -> Report {
        var md = "| 情境 | 組 | 段數 | 階段 | 字錯率 | 專有名詞 | 關鍵詞 |\n|---|---|---:|---|---:|---:|---:|\n"
        var timing = "| 情境 | 組 | 放開→貼出 中位／最慢 | 背景整理 中位／最慢 | 整理結果 |\n|---|---|---|---|---|\n"
        for condition in Array(Set(rows.map(\.condition))).sorted() {
            for (group, pick) in [("短句", { (f: String) in f.hasPrefix("s") }), ("多句", { (f: String) in f.hasPrefix("m") })] {
                let rs = rows.filter { $0.condition == condition && pick($0.file) }
                guard !rs.isEmpty else { continue }
                var stages: [(String, (Row) -> String)] = [("s0 辨識", { $0.s0 })]
                if rs.contains(where: { $0.cloudOutcome != nil }) { stages.append(("雲端辨識", { $0.cloud ?? $0.s1 })) }   // 失敗段落算 Apple 的（產品退路）
                stages += [("貼出", { $0.pasted }), ("整理後", { $0.final })]
                for (stage, text) in stages {
                    var e = 0, n = 0, th = 0, tt = 0, kh = 0, kt = 0
                    for r in rs {
                        guard let ref = Reference.forFile(r.file, manifest) else { continue }
                        let hyp = text(r)
                        let (ee, nn) = Score.errors(hyp, ref); e += ee; n += nn
                        for term in manifest.terms where Score.contains(ref.verbatim, term) { tt += 1; if Score.contains(hyp, term) { th += 1 } }
                        for k in ref.keywords { kt += 1; if Score.contains(hyp, k) { kh += 1 } }
                    }
                    md += "| \(condition) | \(group) | \(rs.count) | \(stage) | \(String(format: "%.1f%%", 100 * Double(e) / Double(max(n, 1)))) | \(th)/\(tt) | \(kh)/\(kt) |\n"
                }
                let tf = rs.map { $0.tFinal + ($0.tCloud ?? 0) }.sorted(), tc = rs.map(\.tCleanup).sorted()
                var outcomes: [String: Int] = [:]
                for r in rs { outcomes[r.cleanupOutcome.components(separatedBy: "(").first ?? r.cleanupOutcome, default: 0] += 1 }
                var cloudOutcomes: [String: Int] = [:]
                for r in rs { if let o = r.cloudOutcome { cloudOutcomes[o, default: 0] += 1 } }
                let cloudNote = cloudOutcomes.isEmpty ? "" : "｜雲端 " + cloudOutcomes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "、")
                timing += "| \(condition) | \(group) | \(Bench.fmt(tf[tf.count / 2]))／\(Bench.fmt(tf.last!)) s | \(Bench.fmt(tc[tc.count / 2]))／\(Bench.fmt(tc.last!)) s | \(outcomes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "、"))\(cloudNote) |\n"
            }
        }
        return Report(markdown: md + "\n" + timing)
    }
}
