import Foundation
@preconcurrency import AVFAudio

/// 雲端辨識模式（`--cloud groq|gemini|dashscope`）：照 KeyboardVoiceHost 的 `.cloud` 分支，
/// 把整段錄音（16 kHz 單聲道）用 CloudASR.transcribe 重辨識，結果取代 Apple 的定稿再走後面的貼出／整理。
/// key 只從 ~/.config/utuvo-type-bench/keys.env 讀（GROQ_API_KEY／GEMINI_API_KEY／DASHSCOPE_API_KEY），不印、不寫進結果。
enum CloudMode {
    static let keysFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/utuvo-type-bench/keys.env")

    static func provider(_ name: String) throws -> SmartCleanup.Provider {
        guard let p = SmartCleanup.Provider(rawValue: name), CloudASR.supports(p) else {
            throw BenchError.badArgs("--cloud 只接受 groq、gemini、dashscope")
        }
        return p
    }

    static func key(for provider: SmartCleanup.Provider) throws -> String {
        let name: String
        switch provider {
        case .groq: name = "GROQ_API_KEY"
        case .gemini: name = "GEMINI_API_KEY"
        case .dashscope: name = "DASHSCOPE_API_KEY"
        case .claude, .custom: throw BenchError.badArgs("\(provider.rawValue) 不支援雲端辨識")
        }
        guard let text = try? String(contentsOf: keysFile, encoding: .utf8) else {
            throw BenchError.badArgs("讀不到 \(keysFile.path)")
        }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0] == name || parts[0] == "export \(name)" else { continue }
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !value.isEmpty { return value }
        }
        throw BenchError.badArgs("\(keysFile.path) 裡沒有 \(name)")
    }

    /// 整段音檔 → 16 kHz 單聲道 Float（產品端由 PCMAccumulator 從麥克風 buffer 轉；這裡從檔案一次轉完）。
    static func samples16k(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: input)
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw BenchError.badArgs("無法轉 16 kHz") }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * 16_000 / inFormat.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw error }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    struct Result { let text: String?; let outcome: String; let seconds: Double }

    /// 產品同一個呼叫（同一份逾時預算 CloudASR.timeLimit）；紀錄注入，不寫 App Group。
    static func run(_ url: URL, language: String, personal: [String], provider: SmartCleanup.Provider, key: String) async throws -> Result {
        let samples = try samples16k(url)
        let hotwords = Array(SpeechEngine.unifiedHints(personal: personal).prefix(80))
        let box = OutcomeBox()
        let t0 = ContinuousClock.now
        let text = await CloudASR.transcribe(samples, language: language, hotwords: hotwords, provider: provider, key: key,
                                             transport: { request in
            let started = ContinuousClock.now
            do {
                let result = try await URLSession.shared.data(for: request)
                let elapsed = Bench.fmt(Bench.seconds(started.duration(to: .now)))
                let http = result.1 as? HTTPURLResponse
                let status = http.map { String($0.statusCode) } ?? "no-http-response"
                let retryAfter = http?.value(forHTTPHeaderField: "Retry-After") ?? "—"
                print("ASR request HTTP \(status)｜\(elapsed)s｜Retry-After \(retryAfter)")
                return result
            } catch {
                print("ASR request transport error｜\(Bench.fmt(Bench.seconds(started.duration(to: .now))))s｜\(error)")
                throw error
            }
        }, log: { _, _, _, outcome, _, _ in box.set(outcome) })
        return Result(text: text, outcome: box.value ?? "none", seconds: Bench.seconds(t0.duration(to: .now)))
    }
}

extension CloudMode {
    /// 探針：真 key 第一次打時看原始回應（HTTP 狀態＋本體前 2000 字）再看 parse 結果，依實測修 makeRequest／parse。
    /// 不設逾時上限、不印 request（header 裡有 key）。音檔是合成測試聲音，不含個資。
    /// 用法：KeyboardChainBench probe-cloud <groq|gemini|dashscope> <音檔.wav> [語言，預設 zh-TW]
    static func probe(_ args: [String]) async throws {
        guard args.count >= 2 else { throw BenchError.badArgs("用法：probe-cloud <groq|gemini|dashscope> <音檔.wav> [zh-TW]") }
        let provider = try provider(args[0])
        let key = try key(for: provider)
        let language = args.count > 2 ? args[2] : "zh-TW"
        let samples = try samples16k(URL(fileURLWithPath: args[1]))
        let hotwords = Array(SpeechEngine.unifiedHints(personal: []).prefix(80))
        let request = try CloudASR.makeRequest(provider: provider, key: key, wav: CloudASR.wav(samples), language: language, hotwords: hotwords)
        let t0 = ContinuousClock.now
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        print("\(provider.rawValue) HTTP \(status)｜\(Bench.fmt(Bench.seconds(t0.duration(to: .now))))s｜音檔 \(Bench.fmt(Double(samples.count) / 16_000))s")
        print(String(decoding: data.prefix(2000), as: UTF8.self))
        do { print("parse → \(try CloudASR.parse(data, provider: provider))") }
        catch { print("parse 失敗：\(error)") }
    }
}
