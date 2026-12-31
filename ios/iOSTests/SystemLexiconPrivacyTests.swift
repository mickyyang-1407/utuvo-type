import XCTest
import UTUVOTypeCore
@testable import UTUVOTypeiOS

/// 系統詞彙（iPhone給鍵盤的文字替換、聯絡人姓名）只准留在手機上。
/// 這裡用編出來的假姓名，檢查四家服務實際組出來的請求；同一個詞放進個人字典時才可以送。
final class SystemLexiconPrivacyTests: XCTestCase {
    /// 都是編的，不是真的聯絡人。
    private static let fakeChinese = "測試姓名甲"
    private static let fakeLatin = "Zorvaneth"
    /// 聽錯的寫法：拼字修正有這個詞當比對目標時，會改成`fakeLatin`。
    private static let misheard = "Zorvanoth"
    private static var fakes: [String] { [fakeChinese, fakeLatin] }

    private static let speech: [SmartCleanup.Provider] = [.groq, .gemini, .dashscope, .openai]

    private var savedLexicon: Any?
    private var savedDictionary: DictionarySync?

    override func setUp() {
        super.setUp()
        savedLexicon = LearnedVocabulary.defaults.object(forKey: LearnedVocabulary.lexiconKey)
        savedDictionary = DictionaryStore.shared.syncState
        DictionaryStore.shared.write(DictionarySync(plain: [:]))
        LearnedVocabulary.storeLexicon(Self.fakes)
        XCTAssertEqual(LearnedVocabulary.lexicon, Self.fakes, "假姓名要真的在系統詞彙裡，不然下面都是白測")
    }

    override func tearDown() {
        LearnedVocabulary.defaults.set(savedLexicon, forKey: LearnedVocabulary.lexiconKey)
        if let savedDictionary { DictionaryStore.shared.write(savedDictionary) }
        super.tearDown()
    }

    private func addFakesToPersonalDictionary() {
        DictionaryStore.shared.write(DictionarySync(plain: Dictionary(uniqueKeysWithValues: Self.fakes.map { ($0, "") })))
    }

    // MARK: - 攔下請求

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []
        func add(_ request: URLRequest) -> Int { lock.withLock { requests.append(request); return requests.count } }
        /// 每個請求：網址、標頭、內容全部攤成文字。
        var contents: [String] {
            lock.withLock { requests }.map { request in
                (request.url?.absoluteString.removingPercentEncoding ?? "")
                    + (request.allHTTPHeaderFields ?? [:]).map { "\($0): \($1)" }.joined(separator: "\n")
                    + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            }
        }
        var hosts: Set<String> { Set(lock.withLock { requests }.compactMap { $0.url?.host }) }
    }

    /// `failFirst`：前幾個請求回`status`，之後都成功。
    private static func transport(_ sent: Sent, failFirst: Int = 0, status: Int = 429, reply: String = "請確認這段文字") -> SmartCleanup.Transport {
        { request in
            let number = sent.add(request)
            let body: [String: Any] = ["text": reply, "choices": [["message": ["content": reply]]],
                                       "candidates": [["content": ["parts": [["text": reply]]]]]]
            return (try JSONSerialization.data(withJSONObject: body),
                    HTTPURLResponse(url: request.url!, statusCode: number <= failFirst ? status : 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static let audio = (0..<48_000).map { Float(sin(Double($0) * 0.05)) * 0.3 }
    private static let quiet: CloudASR.Log = { _, _, _, _, _, _ in }

    /// 整段送、備援、邊錄邊傳、邊錄邊傳失敗後整段重送：每一條路實際送出的內容。
    @MainActor
    private func recordingRequests(_ provider: SmartCleanup.Provider, language: String) async -> [(name: String, sent: Sent)] {
        let hotwords = KeyboardVoiceHost.hotwords(for: .cloud, language: language)
        let backup: SmartCleanup.Provider = provider == .openai ? .groq : .openai
        var result: [(String, Sent)] = []

        let whole = Sent()
        _ = await CloudASR.transcribeResult(Self.audio, language: language, hotwords: hotwords, provider: provider, key: "fixture",
                                            transport: Self.transport(whole), log: Self.quiet)
        result.append(("整段送", whole))

        let failover = Sent()
        _ = await CloudASR.transcribeResult(Self.audio, language: language, hotwords: hotwords, provider: provider, key: "fixture",
                                            fallbackProviders: [(backup, "fixture")],
                                            transport: Self.transport(failover, failFirst: 1), log: Self.quiet)
        XCTAssertGreaterThan(failover.hosts.count, 1, "\(provider)：備援要真的有送到第二家")
        result.append(("備援", failover))

        for (name, failures) in [("邊錄邊傳", 0), ("邊錄邊傳失敗後整段重送", 1)] {
            let sent = Sent()
            let live = LiveCloudASR(provider: provider, key: "fixture", language: language, hotwords: hotwords,
                                    backups: [(backup, "fixture")], transport: Self.transport(sent, failFirst: failures))
            await live.submit(Self.audio, sequence: 0)
            _ = await live.finish(last: Self.audio, whole: Self.audio + Self.audio, log: Self.quiet)
            XCTAssertGreaterThan(sent.contents.count, 1, "\(provider)：\(name)要送出不只一次")
            result.append((name, sent))
        }
        return result
    }

    // MARK: - 雲端辨識

    @MainActor
    func testCloudRecognitionNeverCarriesTheSystemLexicon() async {
        let savedTranscribe = DictationRouteSettings.defaults.object(forKey: DictationRouteSettings.geminiTranscribeKey)
        defer { DictationRouteSettings.defaults.set(savedTranscribe, forKey: DictationRouteSettings.geminiTranscribeKey) }
        for inDictionary in [false, true] {
            if inDictionary { addFakesToPersonalDictionary() }
            for provider in Self.speech {
                for transcribe in provider == .gemini ? [true, false] : [true] {
                    DictationRouteSettings.usesGeminiTranscribe = transcribe
                    for language in ["zh-TW", "en-US"] {
                        for (name, sent) in await recordingRequests(provider, language: language) {
                            XCTAssertFalse(sent.contents.isEmpty)
                            for (index, content) in sent.contents.enumerated() {
                                for fake in Self.fakes {
                                    let label = "\(provider)／\(language)／\(name)／第\(index + 1)個請求／\(fake)"
                                    if inDictionary {
                                        XCTAssertTrue(content.contains(fake), "自己加進個人字典的詞照舊要送：\(label)")
                                    } else {
                                        XCTAssertFalse(content.contains(fake), "系統詞彙被送出去了：\(label)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// 開了「欄位脈絡」時提示詞走另一個分支（有詞庫、有前後文），一樣不能帶。
    @MainActor
    func testFieldContextDoesNotBringTheSystemLexiconBack() {
        let context = SmartCleanup.PromptContext(surroundingText: "跟Pro Tools有關的一句話")
        XCTAssertTrue(Set(KeyboardVoiceHost.hotwords(for: .cloud, language: "zh-TW", context: context)).isDisjoint(with: Self.fakes))
        addFakesToPersonalDictionary()
        XCTAssertTrue(Set(KeyboardVoiceHost.hotwords(for: .cloud, language: "zh-TW", context: context)).isSuperset(of: Self.fakes))
    }

    // MARK: - 雲端整理

    func testCloudCleanupNeverCarriesTheSystemLexicon() async {
        for inDictionary in [false, true] {
            if inDictionary { addFakesToPersonalDictionary() }
            for provider in Self.speech {
                let sent = Sent()
                let config = SmartCleanup.Configuration(enabled: true, provider: provider, endpoint: provider.endpoint,
                                                        model: provider.defaultModel, key: "fixture")
                _ = await SmartCleanup.finalize("請確認這段文字", language: "zh-TW", configuration: { config },
                                                transport: Self.transport(sent), onDevice: nil, log: { _, _, _, _ in })
                XCTAssertFalse(sent.contents.isEmpty, "\(provider)")
                for content in sent.contents {
                    for fake in Self.fakes {
                        XCTAssertEqual(content.contains(fake), inDictionary, "整理／\(provider)／\(fake)／在個人字典：\(inDictionary)")
                    }
                }
            }
        }
    }

    // MARK: - 翻譯、改寫、問答

    /// 送出前那一次固定規則清理會修英文專名：拿系統詞彙比對的話，聽錯的字會先變成聯絡人的寫法再送出去。
    func testTextIsNotRespelledFromTheSystemLexiconBeforeSending() async throws {
        let heard = "請把這句話寄給\(Self.misheard)。"
        for inDictionary in [false, true] {
            if inDictionary { addFakesToPersonalDictionary() }
            let cleaned = TextPipeline.beforeSending(language: "zh-TW").clean(heard).output
            let prompts = [
                ("翻譯", TranslatePrompt.system(targetZh: "英文", targetEn: "English", targetCode: "en"), TranslatePrompt.user(cleaned)),
                ("改寫", VoiceModes.speakToEditSystem, VoiceModes.speakToEditUser(original: "原文", instruction: cleaned)),
                ("幫我寫", VoiceModes.helpWriteSystem, VoiceModes.helpWriteUser(before: "", instruction: cleaned, reference: "")),
                ("問答", VoiceModes.askAnythingSystem, VoiceModes.askAnythingUser(question: cleaned)),
            ]
            for provider in Self.speech {
                for (name, system, user) in prompts {
                    let sent = Sent()
                    _ = try await SmartCleanup.complete(system: system, user: user, provider: provider, key: "fixture",
                                                        transport: Self.transport(sent))
                    XCTAssertFalse(sent.contents.isEmpty)
                    for content in sent.contents {
                        XCTAssertFalse(content.contains(Self.fakeChinese) , "\(name)／\(provider)")
                        XCTAssertEqual(content.contains(Self.fakeLatin), inDictionary, "\(name)／\(provider)／在個人字典：\(inDictionary)")
                    }
                }
            }
        }
    }

    // MARK: - Apple辨識

    /// 沒有限定裝置端時，提示詞會跟錄音一起到Apple伺服器。
    @MainActor
    func testAppleServerRecognitionGetsNoSystemLexicon() {
        let server = SpeechEngine.unifiedHints(personal: KeyboardVoiceHost.contextualStrings(for: .cloud), for: .cloud)
        XCTAssertTrue(Set(server).isDisjoint(with: Self.fakes))
        addFakesToPersonalDictionary()
        let withDictionary = SpeechEngine.unifiedHints(personal: KeyboardVoiceHost.contextualStrings(for: .cloud), for: .cloud)
        XCTAssertTrue(Set(withDictionary).isSuperset(of: Self.fakes))
    }

    /// 手機上的辨識、Qwen和貼上前的拼字修正照舊用得到，這次沒有把功能拿掉。
    @MainActor
    func testOnDeviceFeaturesKeepTheSystemLexicon() {
        let apple = SpeechEngine.unifiedHints(personal: KeyboardVoiceHost.contextualStrings(for: .thisDevice), for: .thisDevice)
        XCTAssertTrue(Set(apple).isSuperset(of: Self.fakes))
        XCTAssertTrue(Set(KeyboardVoiceHost.hotwords(for: .thisDevice, language: "zh-TW")).isSuperset(of: Self.fakes))
        XCTAssertTrue(TextPipeline(language: "zh-TW", variant: .zhTW).clean("寄給\(Self.misheard)").output.contains(Self.fakeLatin))
    }

    // MARK: - 以後新增的呼叫點

    /// 有人又直接拿系統詞彙、或繞過`hotwords(for:)`自己組雲端提示詞，這條會紅。
    func testNoNewCodePathReadsTheSystemLexiconDirectly() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var direct: Set<String> = [], builders: Set<String> = [], cloudWithDeviceTerms: [String] = []
        for folder in ["App", "Shared", "Keyboard"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: ios.appendingPathComponent(folder), includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            XCTAssertFalse(files.isEmpty)
            for file in files {
                for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    guard !code.hasPrefix("//"), !code.contains("func ") else { continue }
                    if code.contains("lexiconKey") || code.contains("LearnedVocabulary.lexicon") && !code.contains("lexicon(for:") {
                        direct.insert(file.lastPathComponent)
                    }
                    if code.contains("cloudHints(") { builders.insert(file.lastPathComponent) }
                    if code.contains("CloudASR.transcribe"), code.contains(".thisDevice") { cloudWithDeviceTerms.append(code) }
                }
            }
        }
        XCTAssertEqual(direct, ["CorrectionLearner.swift", "EnglishSuggester.swift"], "只有存放的地方和鍵盤上的拼字建議可以直接讀")
        XCTAssertEqual(builders, ["KeyboardVoiceHost.swift"])
        XCTAssertEqual(cloudWithDeviceTerms, [])
    }
}
