package com.utuvo.type

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A3「說出要怎麼改」＋翻譯的雲端退路：completionRoute 的選擇順序、錯誤訊息短句、
 * HTTP 400 去掉 extraBody 重送。全部用假 transport，不打真網路、不碰真 key。
 */
class AssistantTest {
    private val gemini get() = SmartCleanup.Provider.GEMINI
    private val groq get() = SmartCleanup.Provider.GROQ
    private val dashscope get() = SmartCleanup.Provider.DASHSCOPE
    private val custom get() = SmartCleanup.Provider.CUSTOM
    private val openai get() = SmartCleanup.Provider.OPENAI

    /** 假的世界：一個 provider 有沒有 key / 端點 / 模型。 */
    private fun pick(selected: SmartCleanup.Provider, keys: Set<SmartCleanup.Provider>,
                    noEndpoint: Set<SmartCleanup.Provider> = emptySet(),
                    noModel: Set<SmartCleanup.Provider> = emptySet()) =
        AssistantRoutes.pick(selected,
            key = { if (it in keys) "key-${it.id}" else null },
            endpoint = { if (it in noEndpoint) "" else "https://example.test/${it.id}" },
            model = { if (it in noModel) "" else "model-${it.id}" })

    // MARK: - completionRoute 選擇順序

    @Test
    fun selectedProviderWins() {
        val r = pick(dashscope, setOf(dashscope, groq, gemini))
        assertEquals(dashscope, r?.first)
        assertEquals("key-dashscope", r?.second)
    }

    /** 選的那家沒有 key：別家有也不用（同 iOS；Android 0.3.21 以前會改送別家）。 */
    @Test
    fun otherSavedKeysAreNeverUsed() {
        val all = SmartCleanup.Provider.entries.toSet()
        for (p in all) {
            assertNull(p.id, pick(p, all - p))
            assertEquals(p.id, p, pick(p, all)?.first)
        }
    }

    @Test
    fun noKeyMeansNoRoute() {
        assertNull(pick(dashscope, emptySet()))
    }

    /** 順序固定：選中的先試，之後 Gemini → Claude → OpenAI → Groq → 百鍊 → 自訂（選中哪一家都不重複出現）。 */
    @Test
    fun orderIsSelectedThenGeminiClaudeOpenaiGroqDashscopeCustom() {
        val claude = SmartCleanup.Provider.CLAUDE
        assertEquals(listOf(dashscope, gemini, claude, openai, groq, custom), AssistantRoutes.order(dashscope))
        assertEquals(listOf(groq, gemini, claude, openai, dashscope, custom), AssistantRoutes.order(groq))
        assertEquals(listOf(gemini, claude, openai, groq, dashscope, custom), AssistantRoutes.order(gemini))
        assertEquals(listOf(claude, gemini, openai, groq, dashscope, custom), AssistantRoutes.order(claude))
        assertEquals(listOf(openai, gemini, claude, groq, dashscope, custom), AssistantRoutes.order(openai))
        assertEquals(listOf(custom, gemini, claude, openai, groq, dashscope), AssistantRoutes.order(custom))
    }

    /** Claude 用的寬鬆把關（同 iOS testRelaxedGateAcceptsCorrectionsButRejectsAnswers）。 */
    @Test
    fun relaxedGateAcceptsCorrectionsButRejectsAnswers() {
        val asr = "展覽的 Dolbe Edmos音效是在 Protuos上麵做的，然後送到 Dommiymusic的展場去播放。"
        val fixed = "展覽的 Dolby Atmos 音效是在 Pro Tools 裡面完成的，然後送到 Dommiymusic 的展場去播放。"
        assertTrue(SmartCleanup.accepts(asr, fixed, relaxed = true))
        assertTrue(SmartCleanup.accepts("取樣率用 48K不對是 96K。", "取樣率用 96K。", relaxed = true))
        assertFalse(SmartCleanup.accepts("今天天氣怎麼樣", "今天天氣晴朗，氣溫大約25度，適合出門。", relaxed = true))
        assertFalse(SmartCleanup.accepts("幫我寫一封信給老闆說我明天請假", "老闆您好，我明天因故需要請假一天，敬請核准，謝謝。", relaxed = true))
        assertFalse("多出原文沒有的數字＝在回答", SmartCleanup.accepts("一加一等於多少", "一加一等於二。", relaxed = true))
        assertTrue(SmartCleanup.accepts("票價是 1200，不對是 12,000塊。", "票價是 12000 塊。", relaxed = true))
        assertTrue(SmartCleanup.accepts("書費是三十萬，開學先付十萬五。", "書費是300,000，開學先付105,000。", relaxed = true))
        assertTrue(SmartCleanup.accepts("票價是一萬二，不對，是一萬兩千塊。", "票價是12,000塊。", relaxed = true))
        assertTrue("位數字轉阿拉伯數字不算新數字", SmartCleanup.accepts("十十月十三號下午3:30，在公司的三樓會議室", "10 月 13 號下午3:30，在公司的三樓會議室", relaxed = true))
        assertTrue("清單編號不算新數字", SmartCleanup.accepts("今天有三件事，\n第一更新 Pro Tools\n第二匯出 stems\n第三寫交付說明",
            "今天有三件事：\n1. 更新 Pro Tools\n2. 匯出 stems\n3. 寫交付說明", relaxed = true))
        assertEquals("disabled", SmartCleanup.Provider.CLAUDE.extra().getJSONObject("thinking").getString("type"))
        // 自動條列：預設把「長段落只分段」換成條列規則；關掉維持原句（兩句要能在指示裡找到）。
        assertTrue(SmartCleanup.system(emptyList()).contains(SmartCleanup.PARAGRAPH_LIST_RULE))
        assertTrue(SmartCleanup.system(emptyList(), autoList = false).contains(SmartCleanup.PARAGRAPH_KEEP_RULE))
        // 10-18 Pixel 400「messages: Field required」：拿掉 temperature 時把 messages 一起拿掉了。兩種模型都要有 messages。
        for (m in listOf("claude-haiku-5-5", "openai/gpt-oss-120b")) {
            for (body in listOf(SmartCleanup.body(m, "s", "t", JSONObject()), SmartCleanup.completionBody(m, "s", "u", JSONObject()))) {
                val o = JSONObject(body)
                assertEquals("$m：$body", 2, o.getJSONArray("messages").length())
                assertEquals(m, !m.startsWith("claude-"), o.has("temperature"))
            }
        }
        assertFalse(SmartCleanup.sendsTemperature("claude-haiku-5-5"))
        assertTrue(SmartCleanup.sendsTemperature("openai/gpt-oss-120b"))
    }

    /** 選中的服務沒貼齊（自訂只貼一半）不算數，也不往下一家找。 */
    @Test
    fun incompleteRouteStopsHere() {
        assertNull(pick(custom, setOf(custom, groq), noEndpoint = setOf(custom)))
        assertNull(pick(custom, setOf(custom, groq), noModel = setOf(custom)))
        assertNull(pick(custom, setOf(custom, groq), noEndpoint = setOf(custom, groq)))
        for (p in SmartCleanup.Provider.entries) {
            val all = SmartCleanup.Provider.entries.toSet()
            assertNull(p.id, pick(p, all, noEndpoint = setOf(p)))
            assertNull(p.id, pick(p, all, noModel = setOf(p)))
        }
    }

    /** 自訂服務端點與模型都填好、也有 key → 就用它。 */
    @Test
    fun customRouteIsUsableWhenComplete() {
        assertEquals(custom, pick(custom, setOf(custom, groq))?.first)
    }

    // MARK: - HTTP 400 去掉 extraBody 重送

    @Test
    fun resendsWithoutExtraBodyOn400() {
        val sent = mutableListOf<String>()
        val out = SmartCleanup.complete("https://example.test/x", "gemini-3.8-flash", gemini, "k",
            Assistant.EDIT_SYSTEM, Assistant.editUser("明天開會", "改成正式一點"), 5000) { _, _, body, _, _ ->
            sent += body
            if (body.contains("reasoning_effort")) throw CloudLlm.HttpError(400)
            " 明天正式開會  "
        }
        assertEquals(2, sent.size)                                   // 有 extra 失敗 → 去掉 extra 重送一次
        assertTrue(sent[0].contains("reasoning_effort"))
        assertFalse(sent[1].contains("reasoning_effort"))
        assertEquals("明天正式開會", out)                             // 回來去空白
    }

    /** 沒有 extraBody 的服務（例如自訂）不重送——再送一次一樣的東西。 */
    @Test
    fun doesNotResendWhenThereIsNoExtraBody() {
        var calls = 0
        val e = runCatching {
            SmartCleanup.complete("https://example.test/x", "my-model", custom, "k", "sys", "user", 5000) { _, _, _, _, _ ->
                calls++
                throw CloudLlm.HttpError(400)
            }
        }.exceptionOrNull()
        assertEquals(1, calls)
        assertTrue(e is CloudLlm.HttpError && e.code == 400)
    }

    /** 400 以外不重送（401 是 key 錯，重送沒用）。 */
    @Test
    fun doesNotResendOnOtherCodes() {
        var calls = 0
        val e = runCatching {
            SmartCleanup.complete("https://example.test/x", "gemini-3.8-flash", gemini, "k", "sys", "user", 5000) { _, _, _, _, _ ->
                calls++
                throw CloudLlm.HttpError(401)
            }
        }.exceptionOrNull()
        assertEquals(1, calls)
        assertTrue(e is CloudLlm.HttpError && e.code == 401)
    }

    @Test
    fun rejectsMissingConfiguration() {
        assertTrue(runCatching {
            SmartCleanup.complete("", "m", gemini, "k", "sys", "user", 5000) { _, _, _, _, _ -> "" }
        }.exceptionOrNull() is SmartCleanup.NotConfigured)
        assertTrue(runCatching {
            SmartCleanup.complete("https://example.test/x", "m", gemini, "", "sys", "user", 5000) { _, _, _, _, _ -> "" }
        }.exceptionOrNull() is SmartCleanup.NotConfigured)
    }

    @Test
    fun emptyOutputIsReportedNotSilentlyInserted() {
        // 只有一個空的程式碼框也算空的：不然改寫會拿它蓋掉使用者選的原文。
        for (nothing in listOf("   ", "```\n\n```", "```text\n   \n```", "``````", "```", "好的，以下是結果：\n```\n```", "Here is the result:\n```text\n```")) {
            val e = runCatching {
                SmartCleanup.complete("https://example.test/x", "gemini-3.8-flash", gemini, "k", "sys", "user", 5000) { _, _, _, _, _ -> nothing }
            }.exceptionOrNull()
            assertTrue("「$nothing」", e is SmartCleanup.EmptyOutput)
        }
        for (something in listOf("```\nx\n```", "```hello```", "好的，以下是結果：\n```\n明天三點\n```", "👍", "?")) {
            assertEquals("有內容的照舊", something, SmartCleanup.complete("https://example.test/x", "gemini-3.8-flash", gemini, "k", "sys", "user", 5000) { _, _, _, _, _ -> something })
        }
    }

    @Test
    fun completionBodyCarriesModelSystemUserAndExtra() {
        val body = JSONObject(SmartCleanup.completionBody("m", "sys", "user", groq.extra()))
        assertEquals("m", body.getString("model"))
        assertEquals(0, body.getInt("temperature"))
        assertFalse(body.getBoolean("stream"))
        val messages = body.getJSONArray("messages")
        assertEquals(2, messages.length())
        assertEquals("system", messages.getJSONObject(0).getString("role"))
        assertEquals("sys", messages.getJSONObject(0).getString("content"))
        assertEquals("user", messages.getJSONObject(1).getString("role"))
        assertEquals("user", messages.getJSONObject(1).getString("content"))
        assertEquals("low", body.getString("reasoning_effort"))
        // 逐字稿把關用的 <<< >>> 包裹不該出現在改寫／翻譯。
        assertFalse(body.getJSONArray("messages").getJSONObject(1).getString("content").contains("<<<"))
    }

    // MARK: - 錯誤訊息（兩行內、含補救方法；三種介面語言）

    /** 每一種失敗在三種介面語言該講的話（繁中、英文、簡中）。 */
    private val told: List<Pair<Throwable, List<String>>> = listOf(
        CloudLlm.HttpError(401) to listOf("雲端 key 被拒：到設定→智慧整理重貼",
            "API key rejected. Paste it again in Settings → Smart Refine", "云端 key 被拒：到设置→智能整理重新粘贴"),
        CloudLlm.HttpError(403) to listOf("雲端 key 被拒：到設定→智慧整理重貼",
            "API key rejected. Paste it again in Settings → Smart Refine", "云端 key 被拒：到设置→智能整理重新粘贴"),
        CloudLlm.HttpError(429) to listOf("雲端免費額度用完了（429）", "You’ve used up the free quota (429)", "云端免费额度用完了（429）"),
        CloudLlm.HttpError(400) to listOf("雲端不接受這組參數（400）", "The service didn’t accept this request (400)", "云端不接受这组参数（400）"),
        CloudLlm.HttpError(500) to listOf("雲端服務忙（500）", "The service is busy (500)", "云端服务繁忙（500）"),
        CloudLlm.HttpError(418) to listOf("雲端回應錯誤 418", "The service returned an error (418)", "云端返回错误 418"),
        java.net.SocketTimeoutException() to listOf("雲端逾時，稍後再試", "The service took too long. Try again in a moment", "云端超时，稍后再试"),
        java.net.UnknownHostException() to listOf("連不上網：確認鍵盤有網路權限",
            "No connection. Check that the keyboard has network access", "连不上网：确认键盘有网络权限"),
        java.net.ConnectException() to listOf("連不上網：確認鍵盤有網路權限",
            "No connection. Check that the keyboard has network access", "连不上网：确认键盘有网络权限"),
        IllegalStateException("boom") to listOf("雲端回應看不懂", "Couldn’t read the service’s reply", "看不懂云端返回的内容"),
        Translation.OnDeviceFailed(IllegalStateException("download failed")) to
            listOf("手機上的離線翻譯沒有成功", "on-device translation didn’t work", "手机上的离线翻译没有成功"),
        SmartCleanup.EmptyOutput() to listOf("模型沒有回傳內容", "The model returned nothing", "模型没有返回内容"),
    )

    private val languages = listOf("values", "values-en", "values-zh-rCN")

    private fun string(res: Int, language: String): String {
        val name = R.string::class.java.fields.first { it.getInt(null) == res }.name
        val folder = generateSequence(java.io.File(System.getProperty("user.dir")!!).absoluteFile) { it.parentFile }
            .flatMap { sequenceOf(java.io.File(it, "src/main/res"), java.io.File(it, "app/src/main/res")) }.first { it.isDirectory }
        val xml = java.io.File(folder, "$language/strings.xml").readText()
        return requireNotNull(Regex("<string name=\"$name\">(.*?)</string>").find(xml)) { "$language 沒有 $name" }.groupValues[1]
    }

    private fun say(message: AssistantErrors.Message, language: String): String =
        string(message.res, language).let { if (message.code == null) it else it.replace("%1\$d", "${message.code}") }

    /** 鍵盤提示大約兩行；超過就是版面爆掉。英文字母窄，放得下的字數多一倍。 */
    private fun assertShort(text: String, language: String) {
        assertTrue("too long (${text.length}): $text", text.length <= if (language == "values-en") 60 else 30)
        assertTrue("should fit on one visual line: $text", !text.contains("\n"))
    }

    // 保留繁中鍵盤既有的長度、補救說明及錯誤碼對照，從實際資源取得文字。
    private fun httpText(code: Int) = say(AssistantErrors.forHttpCode(code), "values")
    private fun errorText(error: Throwable) = say(AssistantErrors.detail(error), "values")
    private fun assertShort(text: String) = assertShort(text, "values")

    @Test
    fun httpErrorsSayWhatBrokeAndHowToFixIt() {
        assertShort(httpText(401))
        assertShort(httpText(403))
        assertShort(httpText(429))
        assertShort(httpText(400))
        assertShort(httpText(500))
        assertShort(httpText(418))
        assertEquals("雲端 key 被拒：到設定→智慧整理重貼", httpText(401))
        assertEquals("雲端 key 被拒：到設定→智慧整理重貼", httpText(403))
        assertEquals("雲端免費額度用完了（429）", httpText(429))
        assertTrue(httpText(401).contains("設定→智慧整理"))
        assertTrue(httpText(500).contains("500"))
    }

    @Test
    fun networkErrorsExplainNotAVagueSystemMessage() {
        assertShort(errorText(java.net.SocketTimeoutException()))
        assertShort(errorText(java.net.UnknownHostException()))
        assertShort(errorText(java.net.ConnectException()))
        assertShort(errorText(IllegalStateException("boom")))
        assertTrue(errorText(java.net.SocketTimeoutException()).contains("逾時"))
        assertTrue(errorText(java.net.UnknownHostException()).contains("網"))
        assertFalse(errorText(IllegalStateException("boom")).contains("boom"))
    }

    @Test
    fun httpErrorObjectsDescribeLikeTheirCodes() {
        assertEquals(httpText(429), errorText(CloudLlm.HttpError(429)))
        assertEquals(httpText(401), errorText(CloudLlm.HttpError(401)))
    }

    /** 沒有 key 時要告訴他去哪裡加，不是丟一句「無法完成作業」。 */
    @Test
    fun noKeyMessagePointsToSettings() {
        val noKey = string(R.string.assistant_no_key, "values").replace("%1\$s", "Groq")
        assertShort(noKey)
        assertTrue(noKey.contains("設定→智慧整理"))
        assertTrue(noKey.contains("Groq"))
        assertFalse(noKey.contains("無法完成"))
    }

    @Test
    fun everyFailureIsToldInTheInterfaceLanguage() {
        for ((error, expected) in told) for ((language, text) in languages.zip(expected)) {
            assertEquals("$language：$error", text, say(AssistantErrors.detail(error), language))
            assertShort(text, language)
        }
    }

    /** 叫人去的地方，名字要跟設定頁上寫的一樣。 */
    @Test
    fun rejectedKeyNamesTheRealSettingsSection() {
        for (language in languages) {
            val text = say(AssistantErrors.forHttpCode(401), language)
            assertTrue(text, text.contains(string(R.string.tab_settings, language)))
            assertTrue(text, text.contains(string(R.string.smart_toggle, language)))
        }
    }

    @Test
    fun withOnDeviceFallbackSaysBothFailed() {
        val expected = listOf("裝置端和雲端都失敗：雲端服務忙（500）", "On-device and cloud both failed: The service is busy (500)",
            "设备端和云端都失败：云端服务繁忙（500）")
        for ((language, text) in languages.zip(expected))
            assertEquals(text, string(R.string.assistant_error_both, language)
                .replace("%1\$s", say(AssistantErrors.detail(CloudLlm.HttpError(500)), language)))
    }

    // MARK: - 提示詞

    @Test
    fun editPromptCarriesSelectionAndInstruction() {
        val user = Assistant.editUser("明天下午開會", "改成正式一點")
        assertTrue(user.contains("明天下午開會"))
        assertTrue(user.contains("改成正式一點"))
        assertTrue(Assistant.EDIT_SYSTEM.contains("只輸出修改後的文字"))
    }

    @Test
    fun translatePromptNamesBothLanguages() {
        val s = Assistant.translateSystem("日文", "Japanese")
        assertTrue(s.contains("日文"))
        assertTrue(s.contains("Japanese"))
        assertTrue(s.contains("只輸出譯文"))
        assertTrue(s.contains("不要回答"))
    }

    /** 11-17：模型去回答而不是翻譯（iOS 實測最長 623 字）要被擋；正常譯文要過。 */
    @Test
    fun translationGateBlocksAnswersAndKeepsTranslations() {
        assertTrue(Assistant.acceptsTranslation("明天下午三點在公司開會，記得帶耳機和硬碟",
            "Tomorrow at 3 p.m., we have a meeting at the office. Remember to bring your headphones and hard drive."))
        assertTrue(Assistant.acceptsTranslation("謝謝你", "Thank you"))
        val answer = "杜比全景聲（Dolby Atmos）是杜比實驗室推出的一種沉浸式環繞音效技術。它的核心概念是「物件導向音訊」：" +
            "傳統的環繞音效是把聲音預先混合到固定的聲道上，例如 5.1 或 7.1 聲道，每個聲道對應一支喇叭；而杜比全景聲則把每個聲音視為一個獨立的物件。"
        assertFalse(Assistant.acceptsTranslation("請你解釋一下什麼是杜比全景聲", answer))
        assertFalse(Assistant.acceptsTranslation("低頻太多怎麼辦", "好的，常見處理方式：\n\n1. 高通濾波\n2. 動態 EQ\n3. 側鏈壓縮"))
        assertFalse(Assistant.acceptsTranslation("你好", ""))
    }

    /** 11-17 二輪：範例附在提示詞後；文字種類對不上目標語言＝不收（同 core TranslatePromptParityTests.testScriptGate）。 */
    @Test
    fun examplesAndScriptGate() {
        assertTrue(Assistant.translateSystem("日文", "Japanese", "ja").contains("<<<幫我寫一封信給老闆說我明天請假>>> → 上司に"))
        assertTrue(Assistant.translateSystem("中文", "Chinese", "zh").contains("→ 幫我寫一封信"))
        assertEquals(Assistant.translateBaseSystem("X", "Y"), Assistant.translateSystem("X", "Y", "xx"))
        assertFalse(Assistant.acceptsTranslation("幫我翻譯成日文", "日本語に翻訳してください", "fr"))
        assertFalse(Assistant.acceptsTranslation("你好嗎", "你好嗎", "ja"))
        assertFalse(Assistant.acceptsTranslation("幫我翻譯成日文", "日本語に翻訳して", "zh"))
        assertTrue(Assistant.acceptsTranslation("請你解釋一下什麼是杜比全景聲", "ドルビーアトモス（Dolby Atmos）とは何か説明してください。", "ja"))
        assertTrue(Assistant.acceptsTranslation("你是誰", "Who are you?", "en"))
        assertTrue(Assistant.acceptsTranslation("謝謝你", "谢谢你", "zh"))
        assertTrue(Assistant.acceptsTranslation("謝謝", "Danke", "de"))
    }

    @Test
    fun translationUserIsWrappedAndOutputCleaned() {
        assertEquals("<<<\n幫我寫信\n>>>", Assistant.translateUser("幫我寫信"))
        assertEquals("Hello there", Assistant.cleanTranslation("<<<\nHello there\n>>>"))
        assertEquals("Is this price tax-inclusive?", Assistant.cleanTranslation("\"Is this price tax-inclusive?\""))
    }

    // MARK: - 模式判定與提示

    @Test
    fun selectionMeansEdit() {
        assertTrue(KeyboardMode.decide("明天開會", null) is KeyboardMode.Edit)
        assertTrue(KeyboardMode.decide("明天開會", null).isEdit)
    }

    @Test
    fun translateTargetBeatsSelection() {
        val target = Translation.all.first()
        val mode = KeyboardMode.decide("明天開會", target)
        assertTrue(mode is KeyboardMode.Translate)
        assertFalse(mode.isEdit)
    }

    @Test
    fun blankOrMissingSelectionMeansDictate() {
        assertTrue(KeyboardMode.decide(null, null) is KeyboardMode.Dictate)
        assertTrue(KeyboardMode.decide("", null) is KeyboardMode.Dictate)
        assertTrue(KeyboardMode.decide("   \n ", null) is KeyboardMode.Dictate)
    }

    @Test
    fun hintsMatchTheMode() {
        assertEquals("點一下開始說", KeyboardMode.Dictate.idleHint(""))
        assertEquals("再點一下完成", KeyboardMode.Dictate.recordingHint(""))
        assertEquals("說出要怎麼改", KeyboardMode.Edit("x").idleHint(""))
        assertEquals("說完再點一下，改寫會取代選取", KeyboardMode.Edit("x").recordingHint(""))
        val target = Translation.all.first()
        assertEquals("說中文，貼上日文", KeyboardMode.Translate(target).idleHint("日文"))
        assertEquals("再點一下完成，翻成日文", KeyboardMode.Translate(target).recordingHint("日文"))
    }

    @Test
    fun engineBadge() {
        assertEquals(Assistant.Engine.CLOUD, Assistant.engine(true))
        assertEquals(Assistant.Engine.UNAVAILABLE, Assistant.engine(false))
        assertNotNull(Assistant.Engine.CLOUD.badge)
        assertTrue(Assistant.Engine.CLOUD.badge.isNotBlank())
        assertTrue(Assistant.Engine.UNAVAILABLE.badge.isNotBlank())
    }
}
