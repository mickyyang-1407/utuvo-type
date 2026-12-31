import XCTest
import UTUVOTypeCore
@testable import UTUVOTypeApp

private extension HostTrackingTransport {
    /// 串流在開啟連線前交出完整請求，沿用一般請求的佇列及主機紀錄。
    func streamingFailure(_ request: URLRequest) async throws -> ProviderError {
        let (_, response) = try await send(request)
        return .httpStatus(try XCTUnwrap((response as? HTTPURLResponse)?.statusCode))
    }
}

extension BackupFallbackDefaultTests {
    /// 每個入口各跑一份未選過備援的設定，第一家確實回503。所有請求都先登記，未預期的主機也算。
    private func checkOffRoute(_ name: String, host: String = "api.openai.com",
                               paths: [String] = ["/v1/chat/completions"],
                               run: @MainActor (AppModel, HostTrackingTransport, IsolatedContext) async throws -> Void) async throws {
        let context = try IsolatedContext.make()
        defer { context.tearDown() }
        let prefs = AppPreferences(isolation: context)
        prefs.appLanguage = .traditionalChinese
        prefs.cloudASREnabled = true
        prefs.cloudASRProvider = .openai
        prefs.cleanupEnabled = true
        prefs.cleanupProvider = .openai
        prefs.localASRCommand = ""
        prefs.localEditorCommand = ""
        XCTAssertEqual(prefs.latestDiskFallbackSetting(), "off", name)

        let transport = HostTrackingTransport()
        for _ in paths { transport.enqueue(host: host, status: 503, bodyJSON: ["error": "down"]) }
        let model = AppModel(preferences: prefs)
        model.cloudASRTransport = transport
        model.cleanupTransport = transport
        model.cloudASRKeyLookup = { _ in "fixture" }
        model.cleanupKeyLookup = { _ in "fixture" }
        model.cloudEditRunner = AppModel.cloudPromptRunner(transport: transport)
        model.cloudTranslationRunner = AppModel.cloudPromptRunner(transport: transport)
        model.localEditorTranslationRunner = { _, _ in nil }
        model.bailianTransport = BailianTransport(
            credential: { "fixture" },
            bytes: { _, request in throw try await transport.streamingFailure(request) },
            socket: { _, request in throw try await transport.streamingFailure(request) }
        )
        try await run(model, transport, context)
        await model.waitForBackgroundCleanup()
        await model.waitForHistoryRetry()

        let primary = transport.calls.filter { $0.host == host }
        let other = transport.calls.filter { $0.host != host }
        XCTAssertFalse(primary.isEmpty, "\(name)沒有進入主服務")
        XCTAssertEqual(primary.map(\.path), paths, name)
        XCTAssertEqual(primary.map(\.status), Array(repeating: 503, count: paths.count), name)
        XCTAssertEqual(other.map(\.host), [], name)
        XCTAssertEqual(prefs.latestDiskFallbackSetting(), "off", name)
        print("入口=\(name) 主機=\(host) 狀態=\(primary.compactMap(\.status)) 其他主機=\(other.count)")
    }

    func testOffRouteCloudASR() async throws {
        try await checkOffRoute("雲端辨識", paths: ["/v1/audio/transcriptions"]) { model, _, context in
            model.preferences.cleanupEnabled = false
            // Fast只做辨識，後續的整理錯誤不會蓋掉這次辨識的503。
            model.prepareDictation(mode: .fast)
            await model.completeSyntheticCloudASRDictation(pcm16: pcm16Sample(), audioURL: try tempAudioFile(in: context),
                                                           duration: 1, localFallbackTranscript: "本機結果")
            XCTAssertTrue(model.statusMessage.contains("http:503"), model.statusMessage)
            XCTAssertEqual(model.lastOutput, "本機結果")
        }
    }

    func testOffRouteOnePassAndRegularASRFailAtSameGeminiHost() async throws {
        let path = MacCloudASR.Provider.gemini.endpoint.path
        try await checkOffRoute("一段式及一般辨識", host: "generativelanguage.googleapis.com", paths: [path, path]) {
            model, transport, context in
            model.preferences.cloudASRProvider = .gemini
            model.preferences.cleanupProvider = .gemini
            model.preferences.cloudOnePassCleanup = true
            model.prepareDictation(mode: .smart)
            let result = AudioCaptureResult(audioURL: try tempAudioFile(in: context), speechTranscript: "", duration: 1)
            await model.finishIsolatedCloudCapture(result, pcm: pcm16Sample())
            XCTAssertTrue(transport.calls.first?.userMessage?.contains("整理後的最終文字") == true)
            XCTAssertTrue(transport.calls.last?.userMessage?.contains("逐字轉寫") == true)
            XCTAssertTrue(model.statusMessage.contains("http:503"), model.statusMessage)
        }
    }

    func testOffRoutePauseASRFailureDoesNotStartCleanup() async throws {
        try await checkOffRoute("停頓辨識", paths: ["/v1/audio/transcriptions"]) { model, _, _ in
            model.prepareDictation(mode: .smart)
            model.triggerPauseSpeculationForTesting(pcm: pcm16Sample())
            let result = await model.finishPauseSpeculationForTesting(hasNewSpeech: false) {}
            XCTAssertNil(result)
            model.cancelRecording()
        }
    }

    func testOffRouteBackgroundCleanupAtCapturedTarget() async throws {
        try await checkOffRoute("背景整理") { model, transport, _ in
            let target = FallbackCapturedTarget()
            let text = "請先把資料整理好再開會"
            model.captureDestination = { _ in target }
            model.prepareDictation(mode: .smart)
            await model.completeSyntheticDictation(text)
            await model.waitForBackgroundCleanup()
            XCTAssertEqual(transport.calls.first?.userMessage, SmartCleanup.transcriptMessage(text))
            XCTAssertEqual(target.text, text)
            XCTAssertEqual(target.replacements, 0)
            XCTAssertTrue(model.statusMessage.contains("智慧整理未完成"), model.statusMessage)
        }
    }

    func testOffRouteClipboardCleanup() async throws {
        try await checkOffRoute("剪貼簿整理") { model, transport, _ in
            let text = "這段改用剪貼簿整理"
            var events: [String] = []
            model.onDeliveryEvent = { events.append($0) }
            model.captureDestination = { _ in nil }
            model.prepareDictation(mode: .smart)
            await model.completeSyntheticDictation(text)
            XCTAssertEqual(transport.calls.first?.userMessage, SmartCleanup.transcriptMessage(text))
            // 隔離模式到剪貼簿投遞事件就停止，不實際貼上。
            XCTAssertEqual(events, ["refused", "fallback"])
            XCTAssertEqual(model.lastOutput, text)
            XCTAssertEqual(model.preferences.historyRecords.first?.output, text)
            XCTAssertTrue(model.statusMessage.contains("智慧整理未完成"), model.statusMessage)
        }
    }

    func testOffRouteEditSelection() async throws {
        try await checkOffRoute("改寫選取文字") { model, transport, _ in
            let original = "原本的選取文字"
            let command = "改正式一點"
            model.prepareDictation(mode: .editSelection)
            model.setEditSelectionForTesting(original)
            model.selectionStillThere = { _ in true }
            await model.completeSyntheticDictation(command)
            XCTAssertEqual(transport.calls.first?.systemMessage, EditSelectionPrompt.system)
            XCTAssertEqual(transport.calls.first?.userMessage, EditSelectionPrompt.userMessage(original: original, instruction: command))
            XCTAssertTrue(model.statusMessage.contains("原選取文字未變更"), model.statusMessage)
            XCTAssertNil(model.isolatedPastePayload)
        }
    }

    func testOffRouteAskToWriteWithoutSelection() async throws {
        try await checkAsk(selection: nil, instruction: "幫我寫一段介紹")
    }

    func testOffRouteSelectionExplain() async throws {
        try await checkSelectionShortcut(.explain)
    }

    func testOffRouteSelectionTranslate() async throws {
        try await checkSelectionShortcut(.translate)
    }

    private func checkSelectionShortcut(_ action: ExplainSelection) async throws {
        try await checkOffRoute("選字" + action.cardTitle(zh: true)) { model, transport, _ in
            let selected = "這段是選取的範例文字"
            model.captureContext = { _, _ in LimitedAppContext(selectedText: selected) }
            let failed = expectation(description: "選字請求失敗後更新狀態")
            model.onStateChange = { [weak model] in
                if model?.lastErrorMessage != nil { failed.fulfill() }
            }
            model.explainSelectionPressed(action)
            await fulfillment(of: [failed], timeout: 4)
            XCTAssertTrue(model.lastErrorMessage?.contains(action.cardTitle(zh: true) + "沒有完成") == true)
            XCTAssertEqual(transport.calls.first?.systemMessage, action.systemPrompt(for: selected))
            XCTAssertEqual(transport.calls.first?.userMessage, ExplainSelection.userMessage(selected))
        }
    }

    func testOffRouteAskAboutSelection() async throws {
        try await checkAsk(selection: "這段範例文字", instruction: "這段是什麼意思")
    }

    private func checkAsk(selection: String?, instruction: String) async throws {
        try await checkOffRoute(selection == nil ? "幫我寫" : "問問題") { model, transport, context in
            model.prepareDictation(mode: .smart)
            model.setAskForTesting(selection: selection)
            await model.completeSyntheticCapture(audioURL: try tempAudioFile(in: context), duration: 1) { (instruction, nil) }
            XCTAssertEqual(transport.calls.first?.userMessage, AskAnything.userMessage(instruction: instruction, selection: selection))
            XCTAssertTrue(model.statusMessage.contains("Ask anything 沒有完成"), model.statusMessage)
            XCTAssertTrue(model.preferences.historyRecords.isEmpty)
        }
    }

    func testOffRouteSettingsCleanupProbe() async throws {
        try await checkOffRoute("設定頁測試整理連線") { model, transport, _ in
            let probe = SettingsView.cleanupProbeInput(for: model.preferences)
            let result = await SmartCleanup.clean(probe.text, config: probe.config, transport: transport,
                                                  credentialLookup: { _ in "fixture" })
            XCTAssertNil(result)
            XCTAssertEqual(probe.config.fallbackProvider, "off")
            XCTAssertEqual(transport.calls.first?.userMessage, SmartCleanup.transcriptMessage(probe.text))
        }
    }

    func testOffRouteBailianProbe() async throws {
        try await checkBailianFormat("百鍊測試連線") { model in
            let result = await SettingsView.bailianProbe(endpoint: model.preferences.bailianFormatterEndpoint,
                                                          zh: true, transport: model.bailianTransport)
            XCTAssertTrue(result.isError)
            XCTAssertTrue(result.message.contains("整條 fallback 鏈都失敗"))
        }
    }

    func testOffRouteBailianFormatter() async throws {
        try await checkBailianFormat("百鍊整理") { model in
            model.preferences.backend = .bailian
            model.preferences.cleanupEnabled = false
            model.legacyFormatterRunner = nil
            let text = "請幫我整理會議記錄"
            model.prepareDictation(mode: .smart)
            await model.completeSyntheticDictation(text)
            XCTAssertEqual(model.lastOutput, text)
            XCTAssertTrue(model.statusMessage.contains("百鍊 formatter fallback"), model.statusMessage)
        }
    }

    private func checkBailianFormat(_ name: String, run: @MainActor (AppModel) async -> Void) async throws {
        let models = BailianModel.standardFallbackChain.map(\.rawValue)
        let paths = Array(repeating: "/compatible-mode/v1/chat/completions", count: models.count)
        try await checkOffRoute(name, host: "dashscope.aliyuncs.com", paths: paths) { model, transport, _ in
            await run(model)
            XCTAssertEqual(transport.calls.compactMap(\.model), models)
        }
    }

    func testOffRouteBailianStreamingASR() async throws {
        try await checkOffRoute("百鍊串流辨識", host: "dashscope.aliyuncs.com", paths: ["/api-ws/v1/inference"]) {
            model, transport, _ in
            model.preferences.backend = .local
            XCTAssertNil(model.startIsolatedStreamingASR())
            XCTAssertTrue(transport.calls.isEmpty)
            model.preferences.backend = .bailian
            let task = try XCTUnwrap(model.startIsolatedStreamingASR())
            do {
                _ = try await task.value
                XCTFail("預期百鍊串流連線失敗")
            } catch ProviderError.httpStatus(let code) {
                XCTAssertEqual(code, 503)
            }
        }
    }

    func testOffRouteRetryHistoryAudio() async throws {
        try await checkOffRoute("重試歷史錄音", paths: ["/v1/audio/transcriptions"]) { model, _, context in
            let file = context.applicationSupportDirectory.appendingPathComponent("retry.wav")
            try WhisperAudio.wav(MacCloudASR.samples(fromPCM16: pcm16Sample())).write(to: file)
            let id = UUID()
            let path = try XCTUnwrap(model.preferences.storeRecording(from: file, id: id))
            let record = HistoryRecord(id: id, rawTranscript: "", output: "", duration: 1, mode: .smart,
                                       audioPath: path, status: .failed)
            model.preferences.appendHistory(record, countsTowardStats: false)
            model.retryHistory(record)
            await model.waitForHistoryRetry()
            XCTAssertEqual(model.preferences.historyRecords.map(\.id), [id])
            XCTAssertTrue(model.preferences.historyRecords.first?.note?.contains("http:503") == true, model.statusMessage)
        }
    }

    func testOffRouteReformatHistoryText() async throws {
        try await checkOffRoute("重新整理歷史文字") { model, transport, _ in
            let record = HistoryRecord(rawTranscript: "這是先前留下的逐字稿", output: "舊版整理", duration: 1, mode: .smart)
            model.preferences.appendHistory(record, countsTowardStats: false)
            model.retryHistory(record)
            await model.waitForHistoryRetry()
            XCTAssertEqual(transport.calls.first?.userMessage, SmartCleanup.transcriptMessage(record.rawTranscript))
            XCTAssertEqual(model.retriedHistoryID, record.id)
            XCTAssertEqual(model.preferences.historyRecords.map(\.id), [record.id])
            XCTAssertEqual(model.isolatedClipboard, record.rawTranscript)
            XCTAssertNil(model.isolatedPastePayload)
        }
    }

    func testOffRouteReprocessLastResult() async throws {
        try await checkOffRoute("重新整理最後一段") { model, transport, _ in
            let text = "先記下這段話等一下再整理"
            model.prepareDictation(mode: .fast)
            await model.completeSyntheticDictation(text)
            XCTAssertTrue(transport.calls.isEmpty)
            model.reprocessLastResult()
            let deadline = ContinuousClock.now + .seconds(4)
            while model.isProcessing && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertFalse(model.isProcessing)
            XCTAssertEqual(transport.calls.first?.userMessage, SmartCleanup.transcriptMessage(text))
            XCTAssertEqual(model.preferences.historyRecords.count, 2)
        }
    }

    func testOffRouteVoiceTranslationAndItsCleanup() async throws {
        try await checkOffRoute("翻譯前整理及語音翻譯", paths: ["/v1/chat/completions", "/v1/chat/completions"]) {
            model, transport, _ in
            let text = "今天先把報告寫好"
            model.prepareDictation(mode: .smart)
            await model.completeSyntheticDictation(text, translation: .english)
            let translation = TranslatePrompt.system(targetZh: "英文", targetEn: "English", targetCode: "en")
            XCTAssertNotEqual(transport.calls.first?.systemMessage, translation)
            XCTAssertEqual(transport.calls.first?.userMessage, SmartCleanup.transcriptMessage(text))
            XCTAssertEqual(transport.calls.last?.systemMessage, translation)
            XCTAssertEqual(transport.calls.last?.userMessage, TranslatePrompt.user(text))
            XCTAssertTrue(model.statusMessage.contains("翻譯未完成"), model.statusMessage)
        }
    }

    func testOffRouteLiveCaptionsRequireOnDeviceRecognition() {
        for supported in [true, false] {
            var deviceOnly: [Bool] = []
            AudioCaptureSession.startSpeechPreview(supportsOnDeviceRecognition: supported, hints: ["測試"]) { request in
                deviceOnly.append(request.requiresOnDeviceRecognition)
                XCTAssertEqual(request.contextualStrings, ["測試"])
            }
            XCTAssertEqual(deviceOnly, supported ? [true] : [])
            XCTAssertFalse(deviceOnly.contains(false))
            print("字幕支援裝置內辨識=\(supported) 送交辨識=\(deviceOnly.count) 允許雲端=\(deviceOnly.filter { !$0 }.count)")
        }
    }
}
