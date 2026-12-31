package com.utuvo.type

import android.Manifest
import android.content.Intent
import android.speech.SpeechRecognizer
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.view.inspector.WindowInspector
import android.widget.Button
import android.widget.CompoundButton
import android.widget.EditText
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.utuvo.type.SmartCleanup.Provider
import com.utuvo.type.core.EditScope
import com.utuvo.type.core.VoiceMode
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 隔離模擬器使用。真實偏好、鍵盤和背景工作，最後一層連線只計算有收到內容的請求。 */
@RunWith(AndroidJUnit4::class)
class BackupOffDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val prefs = listOf("smart", "secret", "keyboard").map { PrefsSnapshot(app, it) }
    private val history = HistoryStore.load(app)
    @Volatile private var beforeWrite: () -> Unit = {}
    @Volatile private var responseStatus = 200
    private val posts = CopyOnWriteArrayList<String>()
    /** 只要準備連出去就記，連先暖連線都算；[posts]只算真的送出內容的。 */
    private val opened = CopyOnWriteArrayList<String>()
    private lateinit var activity: MainActivity
    private lateinit var ime: UTUVOImeService
    private lateinit var keyboard: KeyboardView
    private lateinit var keys: KeyboardView.Listener
    private lateinit var field: EditText
    private val turns get() = ime.field("turns") as VoiceTurns
    private val target = Translation.all.first { it.code == "en" }
    private val text = "今天天氣很好"
    /** 使用者現在看得到的那句話：卡片開著時是卡片裡的原因，不然是光球下面的提示。 */
    private val hint get(): String {
        val card = keyboard.field("answerCard") as View
        val told = keyboard.javaClass.declaredFields.firstOrNull { it.name == "answerNote" }
        return (keyboard.field(if (card.isShown && told != null) "answerNote" else "hint") as TextView).text.toString()
    }

    private fun connection(url: URL) = object : HttpURLConnection(url) {
        init { opened.add(url.host) }
        override fun connect() = Unit
        override fun disconnect() = Unit
        override fun usingProxy() = false
        override fun getResponseCode() = responseStatus
        override fun getOutputStream() = object : ByteArrayOutputStream() {
            init { beforeWrite() }
            override fun close() {
                if (size() > 0) posts.add(url.host)
                reset()
                super.close()
            }
        }
        override fun getInputStream(): ByteArrayInputStream {
            val answer = if (url.path.contains("chat/completions")) "It is sunny today." else text
            return ByteArrayInputStream(
                """{"text":"$text","choices":[{"message":{"content":"$answer"}}],"candidates":[{"content":{"parts":[{"text":"$text"}]}}]}"""
                    .toByteArray()
            )
        }
    }

    private fun Any.field(name: String) = javaClass.getDeclaredField(name).apply { isAccessible = true }.get(this)
    private fun View.firstMatch(matches: (View) -> Boolean): View? = when {
        matches(this) -> this
        this is ViewGroup -> (0 until childCount).firstNotNullOfOrNull { getChildAt(it).firstMatch(matches) }
        else -> null
    }

    private fun control(name: String) = requireNotNull(
        activity.window.decorView.firstMatch { it.contentDescription == name }
    ) { "找不到控制項$name" }

    @Before fun connect() {
        testConnection = ::connection
        Provider.entries.forEach { SecretStore.delete(app, it.secretField) }
        SecretStore.save(app, "fixture", Provider.GEMINI.secretField)
        SmartCleanup.setProvider(app, Provider.GROQ)
        SmartCleanup.setFallbackProvider(app, "off")
        SmartCleanup.setEnabled(app, false)
        CloudASR.setEnabled(app, false)
        DictationLanguage.set(app, DictationLanguage.TRADITIONAL_CHINESE)
        val device = UiDevice.getInstance(inst)
        device.executeShellCommand("ime set com.utuvo.type/.UTUVOImeService")
        activity = inst.startActivitySync(Intent(app, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
        inst.waitForIdleSync()
        // 用真正的輸入視窗判斷就緒。系統介面和鍵盤可各自使用不同的語言。
        // 啟動測試會先強制關閉App，系統重新綁鍵盤在忙的機器上要十幾秒，第一個測試要等得到。
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(60)
        var board: KeyboardView? = null
        do {
            inst.runOnMainSync {
                val editor = control("tryField") as EditText
                if (!editor.hasFocus()) editor.requestFocusFromTouch()
                if (editor.hasWindowFocus() && editor.hasFocus()) {
                    board = WindowInspector.getGlobalWindowViews().firstNotNullOfOrNull { root ->
                        root.firstMatch { it is KeyboardView && it.isShown } as? KeyboardView
                    }
                    if (board == null) activity.getSystemService(InputMethodManager::class.java).showSoftInput(editor, 0)
                }
            }
            if (board == null) Thread.sleep(100)
        } while (board == null && System.nanoTime() < deadline)
        inst.runOnMainSync {
            keyboard = requireNotNull(board) { "鍵盤尚未顯示" }
            keys = keyboard.field("listener") as KeyboardView.Listener
            ime = keys.field("this\$0") as UTUVOImeService
            InstrumentationRegistry.getArguments().getString("expectedLanguage")?.let {
                assertEquals(it, ime.resources.configuration.locales[0].toLanguageTag())
            }
            attachField()
        }
    }

    /** 以本地連線接上真實輸入框，避免同一個主執行緒等自己的Binder回呼。 */
    private fun attachField() {
        field = EditText(activity)
        val info = EditorInfo()
        val connection = requireNotNull(field.onCreateInputConnection(info))
        info.packageName = app.packageName
        ime.onCreateInputMethodInterface().startInput(connection, info)
        assertSame(connection, ime.currentInputConnection)
    }

    /** 在設定頁操作一輪，再回到輸入框。換頁會讓系統改綁別的輸入框，等它做完才接回來。 */
    private fun inSettings(actions: () -> Unit) {
        inst.runOnMainSync { control("tab:2").performClick(); actions() }
        inst.waitForIdleSync()
        Thread.sleep(800)
        inst.runOnMainSync {
            control("tab:0").performClick()
            val editor = control("tryField") as EditText
            editor.requestFocusFromTouch()
            activity.getSystemService(InputMethodManager::class.java).showSoftInput(editor, 0)
        }
        waitUntil("從設定頁回到真正顯示的鍵盤") { keyboard.isShown }
        inst.waitForIdleSync()
        inst.runOnMainSync { attachField() }
    }

    @After fun restore() {
        try {
            inst.runOnMainSync {
                if (::keys.isInitialized) keys.onVoiceCancel()
                if (::activity.isInitialized) activity.finish()
            }
            inst.waitForIdleSync()
            prefs.forEach { it.restore() }
            HistoryStore.restore(app, history)
        } finally {
            testConnection = null
        }
    }

    private val missingHint get() = when (ime.resources.configuration.locales[0].language) {
        "en" -> "Add your Groq key in UTUVO Type → Settings → Smart Refine"
        else -> if (ime.resources.configuration.locales[0].country == "CN") "尚未设置Groq密钥：到UTUVO Type设置→智能整理补上"
            else "尚未設定Groq金鑰：到UTUVO Type設定→智慧整理補上"
    }

    private fun expectHint() {
        assertEquals(missingHint, hint)
        assertFalse(turns.cancellable)
        assertFalse(ime.field("listening") as Boolean)
    }

    /** 真的按光球開始講時，會先收起上一張卡片、清掉上一句提示。這裡是直接交字，要先把同樣的事做完，不然讀到的是上一次的。 */
    private fun clearLastTurn() = waitUntil("上一次的卡片和提示要先收掉") {
        if (keyboard.isAnswerCardVisible()) keys.onAnswerDismiss()
        !keyboard.isAnswerCardVisible() && android.os.SystemClock.uptimeMillis() >= ime.field("noticeUntil") as Long
    }

    /** 在現在這一格講的。 */
    private fun spokenHere(mode: KeyboardMode, voice: VoiceMode) = TurnSnapshot(mode, voice, field = (ime.field("fields") as FieldTracker).here)

    /** 直接交入合成逐字稿，驗證錄音開始後才失去金鑰時也不會送給別家。 */
    private fun deliver(mode: KeyboardMode, voice: VoiceMode, expected: Int, reason: String = missingHint) {
        clearLastTurn()
        inst.runOnMainSync {
            if (mode is KeyboardMode.Edit) {
                field.setText(mode.selection)
                field.selectAll()
            }
            val turn = turns.start(spokenHere(mode, voice))
            turns.stopped(turn)
            deliverText(text, turn)
        }
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        var idle = false
        do {
            inst.runOnMainSync { idle = !turns.cancellable && ime.field("refining") == 0 }
            if (!idle) Thread.sleep(25)
        } while (!idle && System.nanoTime() < deadline)
        assertTrue("語音工作未結束", idle)
        (ime.field("cloudWorker") as ExecutorService).submit {}.get(5, TimeUnit.SECONDS)
        inst.waitForIdleSync()
        assertEquals("收到的請求", List(expected) { "generativelanguage.googleapis.com" }, posts.toList())
        if (expected == 0) inst.runOnMainSync {
            assertEquals(reason, hint)
            assertFalse(turns.cancellable)
            assertFalse(ime.field("listening") as Boolean)
        }
    }

    /** 用名稱查字串：同一份測試放到修正前的版本也編得過，才留得下紅燈。 */
    private fun words(name: String, vararg args: Any): String {
        val id = ime.resources.getIdentifier(name, "string", app.packageName)
        return if (id == 0) "沒有字串$name" else ime.getString(id, *args)
    }

    private fun waitUntil(what: String, seconds: Long = 10, done: () -> Boolean) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(seconds)
        var ok = false
        while (!ok && System.nanoTime() < deadline) {
            inst.runOnMainSync { ok = done() }
            if (!ok) Thread.sleep(50)
        }
        assertTrue(what, ok)
    }

    private fun setSwitch(name: String, on: Boolean) {
        val switch = control(name) as CompoundButton
        if (switch.isChecked != on) switch.performClick()
        assertEquals(name, on, switch.isChecked)
    }

    /** 等這次語音與背景送出都結束。 */
    private fun settle() {
        waitUntil("語音工作未結束") { !turns.cancellable && ime.field("refining") == 0 }
        (ime.field("cloudWorker") as ExecutorService).submit {}.get(10, TimeUnit.SECONDS)
        inst.waitForIdleSync()
    }

    /** 像真的錄完音一樣備好錄音、金鑰與傳送關卡。關卡在開始錄音時建立，之後的設定變更都在它之後。 */
    private fun announceRecording() {
        val provider = requireNotNull(CloudASR.route(app)).first
        inst.runOnMainSync {
            keyboard.setListening(true)
            keyboard.setCancelVisible(true)
            keyboard.setHint(CloudASR.serviceName(ime, provider), false)
        }
        waitUntil("要看得到錄音服務與取消鍵") { keyboard.recordingControlsVisible() }
    }

    private fun recorded(): Int {
        val (p, key) = requireNotNull(CloudASR.route(app))
        val turn = turns.start(spokenHere(KeyboardMode.Dictate, VoiceMode.DICTATE))
        // 此處模擬按停後已錄好的樣本，須先實際顯示及驗明去向與取消鍵。
        assertTrue(keyboard.recordingControlsVisible())
        assertEquals(CloudASR.serviceName(ime, p), hint)
        requireNotNull(turns.snapshot(turn)).audioAnnounced = true
        keyboard.setListening(false)
        turns.stopped(turn)
        for ((name, value) in listOf("cloudProvider" to p, "cloudKey" to key, "cloudSamples" to FloatArray(8000) { 0.1f },
            // 上一個測試留下的停錄時間會讓總時限直接過期，什麼都不送，檢查就變成假通過。
            "cloudStoppedAtNanos" to System.nanoTime(), "cloudTransport" to CloudASR.checkedTransport(app))) {
            ime.javaClass.declaredFields.firstOrNull { it.name == name }?.apply { isAccessible = true }?.set(ime, value)
        }
        return turn
    }

    private fun deliverRecording(turn: Int) {
        ime.javaClass.getDeclaredMethod("deliverWithCloud", String::class.java, Int::class.javaPrimitiveType,
            Function0::class.java).apply { isAccessible = true }.invoke(ime, text, turn, {})
    }

    private fun recognize() {
        CloudASR.setEnabled(app, true)
        val (provider, key) = CloudASR.route(app) ?: return
        CloudASR.transcribe(FloatArray(8000) { 0.1f }, "zh-TW", emptyList(), provider, key,
            fallbackProviders = CloudASR.configuredBackups(app, provider))
    }

    @Test fun dictation() {
        recognize()
        assertEquals("收到的錄音請求", emptyList<String>(), posts.toList())
        assertFalse(CloudASR.isReady(app, "zh-TW"))
    }

    @Test fun helpWrite() = deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0)
    @Test fun rewrite() = deliver(KeyboardMode.Edit("原來的句子"), VoiceMode.SPEAK_TO_EDIT, 0)
    @Test fun translate() {
        deliver(KeyboardMode.Translate(target), VoiceMode.DICTATE, 0)
        expectKept("翻譯")
    }
    @Test fun cleanup() {
        SmartCleanup.setEnabled(app, true)
        deliver(KeyboardMode.Dictate, VoiceMode.DICTATE, 0)
        expectKept("智慧整理")
    }

    /** 講完才缺金鑰：什麼都不送，但已經辨識出來的字要留下。 */
    private fun expectKept(where: String) = inst.runOnMainSync {
        assertTrue("$where：講完的字不見了，現在是「${field.text}」", field.text.contains(text))
    }

    @Test fun missingKeyStopsBeforeStartingTheMicrophone() {
        inst.runOnMainSync {
            val before = turns.current
            CloudASR.setEnabled(app, true)
            keys.onOrbTap()
            expectHint()
            CloudASR.setEnabled(app, false)
            for (mode in listOf(VoiceMode.HELP_WRITE, VoiceMode.SPEAK_TO_EDIT, VoiceMode.ASK_ANYTHING)) {
                keys.onVoiceModeSelected(mode)
                if (mode == VoiceMode.SPEAK_TO_EDIT) keys.onEditScopePicked(EditScope.PARAGRAPH)
                else keys.onOrbTap()
                expectHint()
            }
            keys.onTranslatePick(target)
            expectHint()
            assertNull(ime.field("translateTarget"))
            SmartCleanup.setEnabled(app, true)
            keys.onOrbTap()
            expectHint()
            assertEquals(before, turns.current)
            assertTrue(posts.isEmpty())
        }
    }

    @Test fun selectedKeyWorksForEveryRoute() {
        SmartCleanup.setProvider(app, Provider.GEMINI)
        recognize()
        assertEquals(listOf("generativelanguage.googleapis.com"), posts.toList())
        CloudASR.setEnabled(app, false)
        posts.clear()
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 1)
        posts.clear()
        deliver(KeyboardMode.Edit("原來的句子"), VoiceMode.SPEAK_TO_EDIT, 1)
        posts.clear()
        deliver(KeyboardMode.Translate(target), VoiceMode.DICTATE, 1)
        posts.clear()
        SmartCleanup.setEnabled(app, true)
        deliver(KeyboardMode.Dictate, VoiceMode.DICTATE, 1)
    }

    @Test fun pendingTextLosesBackupPermissionBeforeWrite() {
        SmartCleanup.setFallbackProvider(app, "auto")
        // 沒選 Gemini 時連連線都不能開，更不能等到寫出時才攔下。
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0)
        assertTrue(opened.isEmpty())
        SmartCleanup.setProvider(app, Provider.GEMINI)
        beforeWrite = { SmartCleanup.setFallbackProvider(app, "off") }
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0, words("hint_settings_changed_unsent"))
        assertEquals(listOf("generativelanguage.googleapis.com"), opened.toList())
        assertEquals("off", SmartCleanup.fallbackProvider(app))
    }

    @Test fun backupDisabledAfterRecordingNeverReceivesAudio() {
        SmartCleanup.setFallbackProvider(app, "auto")
        CloudASR.setEnabled(app, true)
        assertEquals(Provider.GEMINI, CloudASR.route(app)?.first)
        beforeWrite = { SmartCleanup.setFallbackProvider(app, "off") }
        announceRecording()
        inst.runOnMainSync { deliverRecording(recorded()) }
        (ime.field("cloudWorker") as ExecutorService).submit {}.get(10, TimeUnit.SECONDS)
        inst.waitForIdleSync()
        assertEquals("off", SmartCleanup.fallbackProvider(app))
        assertEquals("送出前已關閉備援", emptyList<String>(), posts.toList())
        inst.runOnMainSync { expectHint() }
        expectKept("雲端辨識")
    }

    @Test fun directCompletionAndTranslationRespectAllSelectedServices() {
        for (provider in Provider.entries.filter { it != Provider.GEMINI }) {
            SmartCleanup.setProvider(app, provider)
            val result = runCatching { SmartCleanup.complete(app, "測試", text) }
            assertEquals(provider.id, emptyList<String>(), posts.toList())
            assertTrue(provider.id, result.exceptionOrNull() is SmartCleanup.NotConfigured)
            assertNull(provider.id, Translation.cloudRoute(app)?.first)
            assertNull(provider.id, CloudASR.route(app)?.first)
        }
    }

    @Test fun explicitBackupOnlyAllowsTheNamedService() {
        SmartCleanup.setFallbackProvider(app, Provider.OPENAI.id)
        assertNull(CloudASR.route(app)?.first)
        assertNull(SmartCleanup.completionRoute(app)?.first)
        SmartCleanup.setFallbackProvider(app, Provider.GEMINI.id)
        recognize()
        assertEquals(listOf("generativelanguage.googleapis.com"), posts.toList())
        posts.clear()
        // 備援只允許辨識，寫作需另外指定。兩邊均核對確切收件人與次數。
        opened.clear()
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0)
        assertTrue(opened.isEmpty())
        SmartCleanup.setProvider(app, Provider.GEMINI)
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 1)
    }

    /** 一把金鑰都沒存的人，在設定頁動過備援開關、點過每一家服務之後，離線翻譯照常能用。 */
    @Test fun offlineTranslationStillWorksAfterUsingTheSettingsPage() {
        SecretStore.delete(app, Provider.GEMINI.secretField)
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        inSettings {
            setSwitch("smartFailoverToggle", true)
            setSwitch("smartFailoverToggle", false)
        }
        assertEquals("off", SmartCleanup.fallbackProvider(app))
        for (provider in Provider.entries.reversed()) inst.runOnMainSync {
            control("smartProvider:${provider.id}").performClick()
            assertEquals(provider, SmartCleanup.provider(app))
            keys.onTranslatePick(target)
            assertEquals("${provider.id}：$hint", target, ime.field("translateTarget"))
            assertTrue("${provider.id}：$hint", ime.field("listening") as Boolean)
            keys.onVoiceCancel()
        }
        val done = java.util.concurrent.CountDownLatch(1)
        var result: Result<String>? = null
        Translation.translate(app, text, target) { result = it; done.countDown() }
        assertTrue("離線翻譯沒有回應", done.await(180, TimeUnit.SECONDS))
        assertFalse("離線翻譯被當成缺金鑰", result!!.exceptionOrNull() is SmartCleanup.NotConfigured)
        android.util.Log.i("UTUVOBackupOff", "離線翻譯：$result")
        assertEquals("沒有金鑰不能連AI服務", emptyList<String>(), posts.toList())
    }

    /** 交一段聽寫的文字，等它貼完（含背景整理）。 */
    private fun dictate(words: String = text) {
        inst.runOnMainSync {
            field.setText("")
            val turn = turns.start(spokenHere(KeyboardMode.Dictate, VoiceMode.DICTATE))
            turns.stopped(turn)
            deliverText(words, turn)
        }
        settle()
    }

    private fun deliverText(words: String, turn: Int) {
        ime.javaClass.getDeclaredMethod("deliver", String::class.java, Int::class.javaPrimitiveType)
            .apply { isAccessible = true }.invoke(ime, words, turn)
    }

    private fun expectPlainText(where: String) = inst.runOnMainSync {
        assertTrue("$where：聽寫的文字要貼出來，現在是「${field.text}」，提示「$hint」", field.text.contains(text))
        assertNotEquals(where, words("hint_missing_provider_key", SmartCleanup.shortName(app, SmartCleanup.provider(app))), hint)
    }

    /** 全新安裝、沒存金鑰、什麼設定都沒動過：直接按光球就能聽寫，不連任何AI服務，也不跳金鑰提示。 */
    @Test fun freshInstallWithoutKeysCanDictate() {
        SecretStore.delete(app, Provider.GEMINI.secretField)
        for (name in listOf("smart", "secret")) app.getSharedPreferences(name, 0).edit().clear().commit()
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        opened.clear()
        assertFalse("智慧整理預設是關的", SmartCleanup.enabled(app))
        inst.runOnMainSync {
            keys.onOrbTap()
            assertTrue("按光球要開始聽，提示「$hint」", ime.field("listening") as Boolean)
            keys.onVoiceCancel()
        }
        dictate()
        expectPlainText("全新安裝")
        inst.runOnMainSync { assertNotEquals("沒開智慧整理就不用提金鑰", words("hint_refine_skipped_no_key"), hint) }
        assertEquals("沒有金鑰不能連AI服務", emptyList<String>(), opened.toList())
    }

    /** 一把金鑰都沒有、打開「智慧整理」：每一家都照常聽寫，貼沒整理過的文字，提示只出現一次。 */
    @Test fun smartRefineWithoutAnyKeyStillDictates() {
        // 每項都有自己的「第一次」。重裝測試 APK 不會清掉主 App 的一次性提示旗標。
        app.getSharedPreferences("smart", 0).edit().remove("noKeyNoticeShown").commit()
        SecretStore.delete(app, Provider.GEMINI.secretField)
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        inSettings { setSwitch("smartToggle", true) }
        opened.clear()
        assertTrue(SmartCleanup.enabled(app))
        val told = mutableListOf<String>()
        for (provider in Provider.entries) {
            inSettings { control("smartProvider:${provider.id}").performClick() }
            assertEquals(provider, SmartCleanup.provider(app))
            inst.runOnMainSync {
                keys.onOrbTap()
                assertTrue("${provider.id}：按光球要開始聽，提示「$hint」", ime.field("listening") as Boolean)
                keys.onVoiceCancel()
            }
            dictate()
            expectPlainText(provider.id)
            inst.runOnMainSync { if (hint == words("hint_refine_skipped_no_key")) told += provider.id }
        }
        assertEquals("沒有金鑰不能連AI服務", emptyList<String>(), opened.toList())
        assertEquals("提示只出現一次", listOf(Provider.entries.first().id), told)
        // 對照：存了金鑰就真的會送去整理，上面的「沒送出」不是計數器壞掉。
        SmartCleanup.setProvider(app, Provider.GROQ)
        SecretStore.save(app, "fixture", Provider.GROQ.secretField)
        dictate()
        assertEquals(listOf("api.groq.com"), posts.toList())
    }

    /** 講完之後才在設定頁刪掉唯一一把金鑰：講過的話照樣貼出來，不送、不丟。 */
    @Test fun deletingTheOnlyKeyAfterSpeakingKeepsTheWords() {
        SecretStore.delete(app, Provider.GEMINI.secretField)
        SecretStore.save(app, "fixture", Provider.GROQ.secretField)
        inSettings { setSwitch("smartToggle", true) }
        opened.clear()
        inst.runOnMainSync {
            field.setText("")
            val turn = turns.start(spokenHere(KeyboardMode.Dictate, VoiceMode.DICTATE))
            turns.stopped(turn)
            val clear = requireNotNull((control("smartSave").parent as ViewGroup).firstMatch {
                it is Button && it.text == activity.getString(R.string.cloud_clear)
            })
            clear.performClick()
            assertFalse(SecretStore.hasKey(app, Provider.GROQ.secretField))
            deliverText(text, turn)
        }
        settle()
        expectPlainText("刪掉金鑰後")
        assertEquals(emptyList<String>(), opened.toList())
    }

    /** 一把金鑰都沒有時，真的需要雲端的功能照樣停下提醒，錄音和文字都不出去。 */
    @Test fun cloudOnlyFeaturesStillStopWithoutAnyKey() {
        SecretStore.delete(app, Provider.GEMINI.secretField)
        SmartCleanup.setEnabled(app, true)
        opened.clear()
        inst.runOnMainSync {
            val before = turns.current
            CloudASR.setEnabled(app, true)
            keys.onOrbTap()
            expectHint()
            CloudASR.setEnabled(app, false)
            for (mode in listOf(VoiceMode.HELP_WRITE, VoiceMode.SPEAK_TO_EDIT, VoiceMode.ASK_ANYTHING)) {
                keys.onVoiceModeSelected(mode)
                if (mode == VoiceMode.SPEAK_TO_EDIT) keys.onEditScopePicked(EditScope.PARAGRAPH) else keys.onOrbTap()
                expectHint()
            }
            field.setText("原來的句子"); field.selectAll()
            keys.onOrbTap()
            expectHint()
            assertEquals("不能開始新的錄音", before, turns.current)
        }
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0)
        deliver(KeyboardMode.Edit("原來的句子"), VoiceMode.SPEAK_TO_EDIT, 0)
        assertEquals(emptyList<String>(), opened.toList())
    }

    /** 備援設成自動、但一把金鑰都沒有：聽寫照常、提示一次；幫我寫、改寫、問問題照樣說缺金鑰，什麼都不送。 */
    @Test fun automaticBackupWithoutAnyKeySendsNothing() {
        // 每項都有自己的「第一次」。重裝測試 APK 不會清掉主 App 的一次性提示旗標。
        app.getSharedPreferences("smart", 0).edit().remove("noKeyNoticeShown").commit()
        SecretStore.delete(app, Provider.GEMINI.secretField)
        SmartCleanup.setFallbackProvider(app, "auto")
        inSettings { setSwitch("smartToggle", true) }
        opened.clear()
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        val told = (1..2).map {
            // 照真的用法先按光球：上一次的提示會在這時清掉，後面看到的才是這一次的。
            inst.runOnMainSync {
                keys.onOrbTap()
                assertTrue("第${it}次按光球要開始聽，提示「$hint」", ime.field("listening") as Boolean)
                keys.onVoiceCancel()
            }
            dictate()
            expectPlainText("第${it}次")
            val shown = hint == words("hint_refine_skipped_no_key")
            if (shown) waitUntil("提示要自己收掉") { hint != words("hint_refine_skipped_no_key") }
            shown
        }
        assertEquals("提示只出現一次", listOf(true, false), told)
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0)
        deliver(KeyboardMode.Edit("原來的句子"), VoiceMode.SPEAK_TO_EDIT, 0)
        deliver(KeyboardMode.Dictate, VoiceMode.ASK_ANYTHING, 0)
        assertEquals("沒有金鑰不能連AI服務", emptyList<String>(), opened.toList())
    }

    /** 存了別家的金鑰、選的那家沒有：按光球時停下提醒，不開始錄；講完才變成這樣就把字貼出來。都不改送別家。 */
    @Test fun anotherServicesKeyStillStopsSmartRefine() {
        inSettings { setSwitch("smartToggle", true) }
        opened.clear()
        inst.runOnMainSync {
            val before = turns.current
            keys.onOrbTap()
            expectHint()
            assertEquals("不能開始新的錄音", before, turns.current)
            field.setText("")
        }
        deliver(KeyboardMode.Dictate, VoiceMode.DICTATE, 0)
        expectKept("智慧整理")
        assertEquals("不能改連別家", emptyList<String>(), opened.toList())
    }

    /** 只在設定頁最下面「雲端翻譯」存百鍊金鑰：翻譯用得到，其他功能不會拿去用。 */
    @Test fun translationKeySavedAtTheBottomIsUsedOnlyForTranslation() {
        SecretStore.delete(app, Provider.GEMINI.secretField)
        inSettings {
            val input = control("cloudKeyField") as EditText
            input.setText("fixture")
            val save = requireNotNull((input.parent as ViewGroup).firstMatch {
                it is Button && it.contentDescription == null && it.text == activity.getString(R.string.cloud_save)
            })
            save.performClick()
            assertTrue(SecretStore.hasKey(app, Provider.DASHSCOPE.secretField))
            assertNull("單獨存金鑰不表示同意改送百鍊", Translation.cloudRoute(app))
            setSwitch("useDashScopeForTranslation", true)
            assertTrue((control("translationDestination") as TextView).text.contains(CloudASR.serviceName(ime, Provider.DASHSCOPE)))
        }
        assertEquals(Provider.DASHSCOPE, Translation.cloudRoute(app)?.first)
        assertNull(SmartCleanup.completionRoute(app))
        assertNull(CloudASR.route(app))
        translateInto(field = "It is sunny today.", hosts = 1)
        // 有存別家的金鑰也一樣：指定給翻譯的這把先用，不會改送沒選的那家。
        SecretStore.save(app, "fixture", Provider.GEMINI.secretField)
        posts.clear()
        translateInto(field = "It is sunny today.", hosts = 1)
        posts.clear()
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0)
        // 雲端真的不能用時退回手機上翻，不是整個擋掉。
        responseStatus = 500
        translateInto(field = null, hosts = 1)
        SmartCleanup.setProvider(app, Provider.OPENAI)
        assertNull("另選服務後不能再回頭用百鍊", Translation.cloudRoute(app))
        SmartCleanup.setProvider(app, Provider.GROQ)
        assertNull("來回切換不能恢復先前的授權", Translation.cloudRoute(app))
    }

    private fun translateInto(field: String?, hosts: Int) {
        clearLastTurn()
        inst.runOnMainSync {
            this.field.setText("")
            val turn = turns.start(spokenHere(KeyboardMode.Translate(target), VoiceMode.DICTATE))
            turns.stopped(turn)
            deliverText(text, turn)
        }
        waitUntil("翻譯未結束", 180) { !turns.cancellable }
        assertEquals("收到的請求", List(hosts) { "dashscope.aliyuncs.com" }, posts.toList())
        inst.runOnMainSync {
            val written = this.field.text.toString()
            assertFalse("被當成缺金鑰：$hint", hint == missingHint || written.isBlank())
            field?.let { assertEquals(it, written) }
        }
    }

    /** 錄完音、還沒送出時在設定頁改選別家：備援開或關，錄音都不送去原本那家。 */
    @Test fun switchingServiceAfterRecordingKeepsTheAudio() = settingsChangeKeepsTheAudio {
        control("smartProvider:gemini").performClick()
        assertEquals(Provider.GEMINI, SmartCleanup.provider(app))
    }

    /** 錄完音、還沒送出時關掉「用這把key辨識語音」：備援開或關，錄音都不送。 */
    @Test fun turningOffCloudSpeechAfterRecordingKeepsTheAudio() = settingsChangeKeepsTheAudio {
        setSwitch("smartCloudAsr", false)
        assertFalse(CloudASR.enabled(app))
    }

    private fun settingsChangeKeepsTheAudio(change: () -> Unit) {
        SecretStore.save(app, "fixture", Provider.GROQ.secretField)
        for (backup in listOf("auto", "off")) {
            inSettings {
                control("smartProvider:groq").performClick()
                setSwitch("smartFailoverToggle", backup == "auto")
                setSwitch("smartCloudAsr", true)
                assertEquals(backup, SmartCleanup.fallbackProvider(app))
            }
            announceRecording()
            inst.runOnMainSync {
                val turn = recorded()
                change()
                deliverRecording(turn)
            }
            settle()
            assertEquals("備援$backup：改設定後仍送出錄音", emptyList<String>(), posts.toList())
            inst.runOnMainSync {
                assertTrue("系統辨識的文字要留下", field.text.contains("今天天氣"))
                assertEquals("備援$backup", words("hint_cloud_changed_fallback"), hint)
            }
        }
    }

    /** 照原本的設定送出：上面兩個測試擋下的是設定變更，不是全部都擋。 */
    @Test fun unchangedSettingsStillSendTheRecording() {
        SecretStore.save(app, "fixture", Provider.GROQ.secretField)
        CloudASR.setEnabled(app, true)
        announceRecording()
        inst.runOnMainSync { deliverRecording(recorded()) }
        settle()
        assertEquals(listOf("api.groq.com"), posts.toList())
        // 設定頁可以在打開開關之前先試錄一段，那一段照常送。
        posts.clear()
        CloudASR.setEnabled(app, false)
        assertEquals(text, CloudASR.transcribe(FloatArray(8000) { 0.1f }, "zh-TW", emptyList(), Provider.GROQ, "fixture",
            transport = CloudASR.checkedTransport(app)))
        assertEquals(listOf("api.groq.com"), posts.toList())
    }

    /** 真的按下光球錄音，錄到一半在設定頁換服務，再按停：講過的每一段都不送。 */
    @Test fun switchingServiceDuringARealRecordingKeepsTheAudio() {
        assumeTrue("這台沒有語音服務", SpeechRecognizer.isRecognitionAvailable(app))
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        SecretStore.save(app, "fixture", Provider.GROQ.secretField)
        SmartCleanup.setFallbackProvider(app, "auto")
        inSettings { setSwitch("smartCloudAsr", true) }
        inst.runOnMainSync {
            keys.onOrbTap()
            assertTrue(hint, ime.field("listening") as Boolean)
            assertNotNull("沒有開始雲端錄音", ime.field("liveCloud"))
        }
        val live = ime.field("liveCloud") as LiveCloudASR
        Thread.sleep(1000)
        inst.runOnMainSync {
            control("smartProvider:gemini").performClick()
            live.submit(FloatArray(48000) { if (it % 2 == 0) 0.3f else -0.3f })
            keys.onOrbTap()
        }
        Thread.sleep(3000)
        inst.runOnMainSync { keys.onVoiceCancel() }
        settle()
        assertEquals("換服務後仍送出錄音", emptyList<String>(), posts.toList())
    }

    /** 等著送出的文字也一樣：改選別家後，備援開著也不送去原本那家，並說清楚沒有送出。 */
    @Test fun switchingServiceBeforeWriteKeepsTheText() {
        SecretStore.save(app, "fixture", Provider.GROQ.secretField)
        for (backup in listOf("auto", "off")) {
            SmartCleanup.setProvider(app, Provider.GROQ)
            SmartCleanup.setFallbackProvider(app, backup)
            beforeWrite = { SmartCleanup.setProvider(app, Provider.GEMINI) }
            inst.runOnMainSync {
                val turn = turns.start(spokenHere(KeyboardMode.Dictate, VoiceMode.HELP_WRITE))
                turns.stopped(turn)
                deliverText(text, turn)
            }
            settle()
            assertEquals("備援$backup", emptyList<String>(), posts.toList())
            inst.runOnMainSync { assertTrue("備援$backup：$hint", hint.contains(words("hint_settings_changed_unsent"))) }
        }
    }

    /** Claude不能辨識語音又沒開備援：設定頁和錄音中的鍵盤都要寫明改用系統的語音服務，錄音不送任何一家AI。 */
    @Test fun claudeWithoutBackupSaysWhereTheAudioGoes() {
        assumeTrue("這台沒有語音服務", SpeechRecognizer.isRecognitionAvailable(app))
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        SecretStore.save(app, "fixture", Provider.GROQ.secretField)
        SecretStore.save(app, "fixture", Provider.CLAUDE.secretField)
        fun notice() = activity.window.decorView.firstMatch { it.contentDescription == "smartCloudAsrUnsupported" } as TextView?
        inSettings {
            setSwitch("smartCloudAsr", true)
            assertFalse("Groq可以辨識語音，不用提醒", notice()?.visibility == View.VISIBLE)
            control("smartProvider:claude").performClick()
            assertEquals("設定頁要寫明", View.VISIBLE, notice()?.visibility)
            assertTrue(notice()!!.text.contains("Claude") && notice()!!.text.contains("Google"))
            assertFalse(control("smartCloudAsrTest").isEnabled)
        }
        inst.runOnMainSync { keys.onOrbTap() }
        val expected = listOf("system", "device").map { words("hint_asr_unsupported_$it", "Claude") }
        waitUntil("錄音中要說明聲音去哪裡，現在是「$hint」") { hint in expected }
        inst.runOnMainSync {
            assertNull("不能開始雲端錄音", ime.field("liveCloud"))
            keys.onVoiceCancel()
            setSwitch("smartFailoverToggle", true)
            assertFalse("有備援能辨識語音就不用提醒", notice()?.visibility == View.VISIBLE)
        }
        assertEquals(emptyList<String>(), posts.toList())
    }

    /** 缺金鑰的提示講的是使用者選的那一家。 */
    @Test fun missingKeyTextNamesTheChosenService() {
        SecretStore.delete(app, Provider.GEMINI.secretField)
        SmartCleanup.setProvider(app, Provider.OPENAI)
        SmartCleanup.setFallbackProvider(app, "auto")
        inst.runOnMainSync {
            val turn = turns.start(spokenHere(KeyboardMode.Dictate, VoiceMode.HELP_WRITE))
            turns.stopped(turn)
            deliverText(text, turn)
        }
        settle()
        inst.runOnMainSync { assertTrue(hint, hint.contains("OpenAI") && !hint.contains("Groq")) }
        assertTrue(posts.isEmpty())
    }

    /** 沿用既有診斷程式的明確參數。假接收端回401，不使用真實帳戶或網路。 */
    @Test fun explicitDiagnosticKeyReachesOnlyItsOwnService() {
        responseStatus = 401
        val error = runCatching {
            SmartCleanup.run(app, text, Provider.GROQ, "diagnostic-fixture", 8000)
        }.exceptionOrNull()
        assertEquals(listOf("api.groq.com"), posts.toList())
        assertTrue(error is CloudLlm.HttpError && error.code == 401)
    }

    @Test fun settingsShowTheActualDestinationAndPermitSwitchingOff() {
        inst.runOnMainSync {
            control("tab:2").performClick()
            val toggle = control("smartFailoverToggle")
            val cloud = control("smartCloudAsr")
            val test = control("smartCloudAsrTest")
            fun route() = ((control("smartLog") as ViewGroup).getChildAt(0) as TextView).text.toString()
            assertTrue(route().contains(missingHint))
            assertFalse(cloud.isEnabled)
            assertFalse(test.isEnabled)
            toggle.performClick()
            assertTrue(cloud.isEnabled)
            assertFalse("關閉雲端辨識時不能測錄", test.isEnabled)
            assertTrue(route().contains("Gemini"))
            assertTrue(route().contains(missingHint))
            cloud.performClick()
            assertTrue(test.isEnabled)
            toggle.performClick()
            assertEquals("off", SmartCleanup.fallbackProvider(app))
            assertFalse(test.isEnabled)
            assertTrue(route().contains(missingHint))
            assertTrue(cloud.isEnabled)
            cloud.performClick()
            assertFalse(CloudASR.enabled(app))
            assertFalse(cloud.isEnabled)
            assertTrue(posts.isEmpty())
        }
    }

    @Test fun offlineOnlyInstallationKeepsOnDeviceTranslation() {
        SecretStore.delete(app, Provider.GEMINI.secretField)
        app.getSharedPreferences("smart", 0).edit().remove("provider").remove("fallbackProvider").commit()
        inst.runOnMainSync {
            control("tab:2").performClick()
            val label = ((control("smartLog") as ViewGroup).getChildAt(0) as TextView).text.toString()
            assertTrue(label.contains(activity.getString(R.string.assistant_provider_none)))
            assertTrue(posts.isEmpty())
        }
    }

    @Test fun automaticBackupStillWorksWhenEnabled() {
        SmartCleanup.setFallbackProvider(app, "auto")
        recognize()
        assertEquals(listOf("generativelanguage.googleapis.com"), posts.toList())
        posts.clear()
        // 備援只允許辨識，寫作需另外指定。兩邊均核對確切收件人與次數。
        opened.clear()
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 0)
        assertTrue(opened.isEmpty())
        SmartCleanup.setProvider(app, Provider.GEMINI)
        deliver(KeyboardMode.Dictate, VoiceMode.HELP_WRITE, 1)
    }
}
