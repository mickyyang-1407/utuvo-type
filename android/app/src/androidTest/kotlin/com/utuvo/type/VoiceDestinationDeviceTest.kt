package com.utuvo.type

import android.Manifest
import android.content.Intent
import android.text.InputType
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnectionWrapper
import android.view.inspector.WindowInspector
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.utuvo.type.SmartCleanup.Provider
import com.utuvo.type.core.EditScope
import com.utuvo.type.core.HistoryRetention
import com.utuvo.type.core.VoiceMode
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 讓真正的鍵盤走完開始、交付、排隊、HTTP寫入和插字。辨識結果由測試提供，不使用外部服務。 */
@RunWith(AndroidJUnit4::class)
class VoiceDestinationDeviceTest {
    @get:org.junit.Rule val currentTestName = org.junit.rules.TestName()
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val prefs = listOf("smart", "secret", "keyboard", "history", "usage").map { PrefsSnapshot(app, it) }
    private val saved = HistoryStore.load(app)
    private val net = RecordingNetwork()
    private lateinit var activity: MainActivity
    private lateinit var field: EditText
    private lateinit var ime: UTUVOImeService
    private lateinit var keys: KeyboardView.Listener
    private val turns get() = ime.privateField("turns") as VoiceTurns
    private val info = EditorInfo()
    private val release = CountDownLatch(1)
    private val utterance = "請確認下週的會議時間"
    private var beforeReads = 0
    private var reportPosition = true
    private var staleSelection: String? = null
    private var stalePrefix: String? = null
    private var beforeLimit: Int? = Int.MAX_VALUE
    private var afterLimit: Int? = Int.MAX_VALUE
    private var duplicateAfterCommit = false
    private var refuseRange = false
    private var refuseCommit = false
    private var ignoreCommit = false
    private var ignoreKey = false
    private var afterRangeDelete: (() -> Unit)? = null
    private var simulateBackspace = false
    private var backspaces = 0
    private var hideSurrounding = false
    private var previousLocalText: android.view.inputmethod.InputConnection? = null

    private fun View.findKeyboard(): KeyboardView? = when (this) {
        is KeyboardView -> this
        is ViewGroup -> (0 until childCount).firstNotNullOfOrNull { getChildAt(it).findKeyboard() }
        else -> null
    }

    private fun ui(block: () -> Unit) {
        var result: Result<Unit>? = null
        inst.runOnMainSync { result = runCatching(block) }
        result!!.getOrThrow()
    }

    @Before fun setup() {
        testConnection = net::connect
        Provider.entries.forEach { SecretStore.delete(app, it.secretField) }
        for (p in listOf(Provider.GROQ, Provider.GEMINI)) SecretStore.save(app, "fixture-" + p.id, p.secretField)
        SmartCleanup.setProvider(app, Provider.GROQ)
        SmartCleanup.setEnabled(app, false)
        SmartCleanup.setIncludeAppContext(app, false)
        SmartCleanup.setFallbackProvider(app, "off")
        SmartCleanup.setCloudRecognitionPreferred(app, false)
        CloudASR.setEnabled(app, false)
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        DictationLanguage.set(app, DictationLanguage.TRADITIONAL_CHINESE)
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        val device = UiDevice.getInstance(inst)
        if (!android.provider.Settings.Secure.getString(app.contentResolver, android.provider.Settings.Secure.DEFAULT_INPUT_METHOD)
                .orEmpty().startsWith("${app.packageName}/")) {
            device.executeShellCommand("ime set com.utuvo.type/.UTUVOImeService")
            Thread.sleep(800)
        }
        activity = inst.startActivitySync(Intent(app, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
        awaitCondition("試打頁必須已取得視窗焦點") {
            var ready = false
            ui { ready = activity.hasWindowFocus() && activity.findViewById<View>(R.id.try_field)?.isShown == true }
            ready
        }
        inst.waitForIdleSync()
        device.waitForIdle(2000)
        // am instrument 重啟目標行程後，系統服務還在重新繫結輸入法，稍等再點一次試打框。
        Thread.sleep(1000)
        val orbDesc = By.desc(java.util.regex.Pattern.compile(listOf("zh-TW", "en", "zh-CN").joinToString("|") { tag ->
            val config = android.content.res.Configuration(app.resources.configuration).apply {
                setLocale(java.util.Locale.forLanguageTag(tag))
            }
            java.util.regex.Pattern.quote(app.createConfigurationContext(config).getString(R.string.orb))
        }))
        val maxAttempts = if (currentTestName.methodName == "reviewSettingsLinkStartsWithTheCompleteSmartHeading") 1 else 3
        var foundOrb = false
        var lastBounds = android.graphics.Rect()
        for (attempt in 1..maxAttempts) {
            if (attempt > 1) {
                ui { activity.finish() }
                device.pressHome()
                Thread.sleep(1000)
                activity = inst.startActivitySync(Intent(app, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
                awaitCondition("試打頁必須已取得視窗焦點") {
                    var ready = false
                    ui { ready = activity.hasWindowFocus() && activity.findViewById<View>(R.id.try_field)?.isShown == true }
                    ready
                }
                inst.waitForIdleSync()
                device.waitForIdle(2000)
            }
            val targetField = requireNotNull(device.wait(Until.findObject(By.desc("tryField")), 8000))
            lastBounds = targetField.visibleBounds
            targetField.click()
            if (device.wait(Until.hasObject(orbDesc), 8000)) {
                foundOrb = true
                break
            }
        }
        if (!foundOrb) {
            var diag = ""
            ui {
                val tf = activity.findViewById<View>(R.id.try_field)
                val views = WindowInspector.getGlobalWindowViews().joinToString { v ->
                    "${v.javaClass.simpleName}(shown=${v.isShown},kb=${v.findKeyboard()?.isShown})"
                }
                diag = "pkg=${device.currentPackageName} bounds=$lastBounds tfShown=${tf?.isShown} tfFocus=${tf?.hasFocus()} ime=${android.provider.Settings.Secure.getString(app.contentResolver, android.provider.Settings.Secure.DEFAULT_INPUT_METHOD)} views=[$views]"
            }
            fail("點試打框後必須出現語音鍵盤: $diag")
        }
        ui {
            val keyboard = WindowInspector.getGlobalWindowViews().firstNotNullOf { it.findKeyboard() }
            keys = keyboard.privateField("listener") as KeyboardView.Listener
            ime = keys.privateField("this\$0") as UTUVOImeService
            // 同一主執行緒的宿主不能經由Binder等自己回覆，使用實際EditText的本地連線。
            field = EditText(activity)
            val actual = requireNotNull(field.onCreateInputConnection(info))
            info.packageName = app.packageName
            info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            val connection = object : InputConnectionWrapper(actual, false) {
                override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                    if (refuseCommit) return false
                    if (ignoreCommit) return true
                    val accepted = super.commitText(text, newCursorPosition)
                    if (accepted && duplicateAfterCommit) {
                        val original = field.text.toString()
                        val pair = original + "|" + original
                        select(pair, pair.length)
                    }
                    return accepted
                }

                override fun sendKeyEvent(event: android.view.KeyEvent): Boolean {
                    if (!simulateBackspace || event.keyCode != android.view.KeyEvent.KEYCODE_DEL)
                        return ignoreKey || super.sendKeyEvent(event)
                    if (event.action == android.view.KeyEvent.ACTION_DOWN) {
                        backspaces++
                        val left = minOf(field.selectionStart, field.selectionEnd)
                        val right = maxOf(field.selectionStart, field.selectionEnd)
                        if (left < right) field.text.delete(left, right)
                        else if (left > 0) field.text.delete(Character.offsetByCodePoints(field.text, left, -1), left)
                    }
                    return true
                }

                override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                    val accepted = !refuseRange && super.deleteSurroundingText(beforeLength, afterLength)
                    afterRangeDelete?.let { it(); return false }
                    return accepted
                }

                override fun setSelection(start: Int, end: Int): Boolean =
                    !refuseRange && super.setSelection(start, end)

                override fun getSelectedText(flags: Int): CharSequence? =
                    staleSelection ?: super.getSelectedText(flags)

                override fun getTextBeforeCursor(n: Int, flags: Int): CharSequence? {
                    stalePrefix?.let { return it.takeLast(n) }
                    beforeReads++
                    return super.getTextBeforeCursor(minOf(n, beforeLimit ?: return null), flags)
                }

                override fun getTextAfterCursor(n: Int, flags: Int): CharSequence? =
                    afterLimit?.let { super.getTextAfterCursor(minOf(n, it), flags) }

                override fun getSurroundingText(beforeLength: Int, afterLength: Int, flags: Int) =
                    if (hideSurrounding) null else previousLocalText?.getSurroundingText(beforeLength, afterLength, flags)
                        ?: super.getSurroundingText(beforeLength, afterLength, flags)

                override fun getExtractedText(request: android.view.inputmethod.ExtractedTextRequest?, flags: Int) =
                    // 模擬也容許舊鍵盤傳null的宿主，讓新舊版本都走到全部文字的傳送入口。
                    if (reportPosition) super.getExtractedText(request ?: android.view.inputmethod.ExtractedTextRequest(), flags) else null
            }
            ime.onCreateInputMethodInterface().startInput(connection, info)
            assertSame(connection, ime.currentInputConnection)
        }
    }

    @After fun restore() {
        release.countDown()
        ui {
            if (::ime.isInitialized) { keys.onVoiceCancel(); ime.onFinishInput() }
            if (::activity.isInitialized) activity.finish()
        }
        inst.waitForIdleSync()
        prefs.forEach { it.restore() }
        HistoryStore.restore(app, saved)
        testConnection = null
    }

    private fun select(text: String, start: Int, end: Int = start) {
        field.setText(text)
        field.setSelection(start, end)
    }

    private fun start(mode: VoiceMode, scope: EditScope? = null) {
        val previous = turns.current
        keys.onVoiceModeSelected(mode)
        if (scope == null) keys.onOrbTap() else keys.onEditScopePicked(scope)
        assertTrue("沒有經過錄音入口", turns.current > previous && turns.cancellable)
    }

    private fun translate() {
        val target = Translation.all.first { it.code == "en" }
        // 不要預先下載ML Kit模型。從選定語言後的錄音入口開始。
        ime.javaClass.getDeclaredField("translateTarget").apply { isAccessible = true }.set(ime, target)
        ime.javaClass.getDeclaredMethod("startListening").apply { isAccessible = true }.invoke(ime)
        assertTrue(turns.cancellable)
    }

    private fun recognized() {
        if (!turns.cancellable) return
        ime.javaClass.getDeclaredMethod("finishSession", String::class.java)
            .apply { isAccessible = true }.invoke(ime, utterance)
    }

    private fun drain() {
        awaitCondition("工作沒有結束", 10000) {
            var idle = false
            ui {
                idle = !turns.cancellable && (ime.privateField("refining") as Int) == 0 &&
                    ime.privateField("cloudAsrRunning") == false
            }
            idle
        }
        (ime.privateField("cloudWorker") as ExecutorService).submit {}.get(5, TimeUnit.SECONDS)
        inst.waitForIdleSync()
    }

    private fun unchanged(text: String, requests: Int = 0) {
        drain()
        assertEquals("實際HTTP寫入次數", requests, net.writes.size)
        ui { assertEquals(text, field.text.toString()) }
    }

    @Test fun paragraphMovedDuringRecognitionNeverLeavesPhone() {
        val two = "甲段\n乙段"
        ui {
            select(two, 1)
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.PARAGRAPH)
            field.setSelection(4)
            recognized()
        }
        unchanged(two)
    }

    @Test fun allTextChangedAtSamePositionCancelsRequest() {
        ui {
            select("原稿", 1)
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.ALL)
            select("新稿", 1)
            recognized()
        }
        unchanged("新稿")
    }

    private fun incompleteParagraph(before: Int?, after: Int?) {
        ui {
            select("甲乙丙丁", 2)
            beforeLimit = before
            afterLimit = after
            keys.onVoiceModeSelected(VoiceMode.SPEAK_TO_EDIT)
            keys.onEditScopePicked(EditScope.PARAGRAPH)
            recognized()
        }
        unchanged("甲乙丙丁")
    }

    private fun retryEditingAfterNoResult(missingStart: Boolean) {
        ui {
            select("甲段", 1)
            if (missingStart) beforeLimit = null
            keys.onVoiceModeSelected(VoiceMode.SPEAK_TO_EDIT)
            keys.onEditScopePicked(EditScope.PARAGRAPH)
            if (!missingStart) assertTrue("第一次應進入錄音", turns.cancellable)
            if (turns.cancellable) {
                ime.javaClass.getDeclaredMethod("finishSession", String::class.java)
                    .apply { isAccessible = true }.invoke(ime, "")
            }
            assertFalse(turns.cancellable)
            beforeLimit = Int.MAX_VALUE
            select("乙段", 1)
            keys.onOrbTap()
            recognized()
        }
        unchanged("乙段")
        ui { assertTrue((ime.privateField("keyboard") as KeyboardView).isScopePickerVisible()) }
    }

    @Test fun retryAfterMissingParagraphMustChooseScopeAgain() = retryEditingAfterNoResult(true)
    @Test fun retryAfterEmptyRecognitionMustChooseScopeAgain() = retryEditingAfterNoResult(false)

    @Test fun unavailableParagraphStartCannotBeAssumedEmpty() = incompleteParagraph(null, 2)
    @Test fun unavailableParagraphEndCannotBeAssumedEmpty() = incompleteParagraph(2, null)
    @Test fun truncatedParagraphStartCannotBeSent() = incompleteParagraph(1, 2)
    @Test fun truncatedParagraphEndCannotBeSent() = incompleteParagraph(2, 1)

    @Test fun shortWindowWithBothParagraphBoundariesAllowsEditingOnlyThatParagraph() {
        ui {
            select("前段\n甲乙\n後段", 4)
            beforeLimit = 2
            afterLimit = 2
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.PARAGRAPH)
            recognized()
        }
        drain()
        val body = net.writes.single().body
        assertTrue("甲乙" in body && "前段" !in body && "後段" !in body)
        ui { assertEquals("前段\n這是一段測試文字\n後段", field.text.toString()) }
    }

    @Test fun stableWholeTextIsSentAndReplacedOnlyOnce() {
        ui { select("原稿", 1); start(VoiceMode.SPEAK_TO_EDIT, EditScope.ALL); recognized() }
        drain()
        assertTrue("原稿" in net.writes.single().body)
        ui { assertEquals("這是一段測試文字", field.text.toString()) }
    }

    @Test fun stableParagraphIsSentAndReplacedOnlyOnce() {
        ui {
            select("甲段\n乙段", 1)
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.PARAGRAPH)
            recognized()
        }
        drain()
        val write = net.writes.single()
        assertEquals("api.groq.com", write.host)
        assertTrue("甲段" in write.body && "乙段" !in write.body)
        ui { assertEquals("這是一段測試文字\n乙段", field.text.toString()) }
    }

    @Test fun helpWriteCannotPickUpDifferentPrefix() {
        ui { select("原稿", 2); start(VoiceMode.HELP_WRITE); select("新稿", 2); recognized() }
        unchanged("新稿")
    }

    @Test fun questionCannotPickUpNewSelection() {
        ui { select("甲段乙段", 0, 2); start(VoiceMode.ASK_ANYTHING); field.setSelection(2, 4); recognized() }
        unchanged("甲段乙段")
    }

    @Test fun sameSelectionAtDifferentPositionBeforeWritingRequestCancels() {
        net.beforeWrite = { ui { field.setSelection(3, 5) } }
        ui { select("甲段，甲段", 0, 2); start(VoiceMode.DICTATE); recognized() }
        unchanged("甲段，甲段")
    }

    @Test fun bufferedSelectionCannotLeaveAfterMovingToAnIdenticalSelection() {
        val buffered = CountDownLatch(1)
        net.afterBuffering = {
            ui { field.setSelection(3, 5) }
            buffered.countDown()
        }
        ui { select("甲段，甲段", 0, 2); start(VoiceMode.DICTATE); recognized() }
        assertTrue("沒有進入HTTP暫存區", buffered.await(8, TimeUnit.SECONDS))
        unchanged("甲段，甲段")
    }

    @Test fun movingAwayAndBackDoesNotRestoreConsent() {
        ui {
            select("甲段，甲段", 0, 2)
            start(VoiceMode.ASK_ANYTHING)
            field.setSelection(3, 5)
            ime.onUpdateSelection(0, 2, 3, 5, -1, -1)
            field.setSelection(0, 2)
            ime.onUpdateSelection(3, 5, 0, 2, -1, -1)
            recognized()
        }
        unchanged("甲段，甲段")
    }

    @Test fun numericFieldCannotBeReadByHelpWrite() {
        ui {
            select("7654321", 7)
            info.inputType = InputType.TYPE_CLASS_NUMBER
            beforeReads = 0
            keys.onVoiceModeSelected(VoiceMode.HELP_WRITE)
            keys.onOrbTap()
            recognized()
        }
        unchanged("7654321")
        assertEquals(0, beforeReads)
    }

    @Test fun secretDeletionNeitherReadsNorRemembersPreviousText() {
        ui {
            select("合成", 2)
            info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            beforeReads = 0
            keys.onDelete()
            assertEquals(0, beforeReads)
            assertNull(ime.privateField("lastDeleted"))
        }
    }

    @Test fun forbiddenSuggestionsDoNotStartSpellingService() {
        ui {
            info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            keys.onInsert("t")
        }
        inst.waitForIdleSync()
        ui { assertNull(ime.privateField("englishSuggester")) }
    }

    @Test fun cloudOffAndBackOnPermanentlyCancelsKeyboardAudio() {
        CloudASR.setEnabled(app, true)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            val recorder = ime.privateField("cloudRecorder") as CloudRecorder
            assertTrue(recorder.isActive)
            Thread.sleep(650)
            CloudASR.setEnabled(app, false)
            CloudASR.setEnabled(app, true)
            recognized()
        }
        unchanged("")
        assertFalse((ime.privateField("cloudRecorder") as CloudRecorder).hasSamplesToClaim)
    }

    @Test fun shortStopBeforeLanguageCheckNeverUploadsOrWaitsForever() {
        CloudASR.setEnabled(app, true)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            assertTrue((ime.privateField("cloudRecorder") as CloudRecorder).isActive)
            assertNull("需在語言包回覆之前停止", ime.privateField("activeIntent"))
            Thread.sleep(650)
            keys.onOrbTap()
        }
        Thread.sleep(1500)
        assertEquals(0, net.writes.size)
        unchanged("")
    }

    @Test fun switchingCleanupProviderAfterRecordingStartsCannotRedirectTextOrPaste() {
        SmartCleanup.setEnabled(app, true)
        SmartCleanup.setIncludeAppContext(app, true)
        ui {
            select("最初的前文", 5)
            start(VoiceMode.DICTATE)
            SmartCleanup.setProvider(app, Provider.GEMINI)
            recognized()
        }
        unchanged("最初的前文")
    }

    @Test fun switchingBackBeforeRecognitionDoesNotReviveCustomDestination() {
        SmartCleanup.setCustom(app, "https://one.invalid/chat", "one")
        SmartCleanup.setProvider(app, Provider.CUSTOM)
        SecretStore.save(app, "fixture", Provider.CUSTOM.secretField)
        ui {
            select("前文", 2)
            start(VoiceMode.HELP_WRITE)
            SmartCleanup.setCustom(app, "https://two.invalid/chat", "two")
            SmartCleanup.setCustom(app, "https://one.invalid/chat", "one")
            recognized()
        }
        unchanged("前文")
    }

    @Test fun providerCannotChangeBetweenCleanupAndTranslation() {
        SmartCleanup.setEnabled(app, true)
        net.response = {
            if (net.writes.size == 1) {
                SmartCleanup.setProvider(app, Provider.GEMINI)
                200 to utterance
            } else 200 to "Please confirm the meeting time next week."
        }
        ui { select("", 0); translate(); recognized() }
        unchanged("", 1)
        assertEquals("api.groq.com", net.writes.single().host)
    }

    @Test fun movingCursorBeforeBackgroundCleanupPreventsSendingAndRewriting() {
        SmartCleanup.setEnabled(app, true)
        net.beforeWrite = { ui { field.setSelection(0) } }
        ui { select("原稿", 2); start(VoiceMode.DICTATE); recognized() }
        drain()
        assertTrue(net.writes.isEmpty())
        ui { assertTrue(field.text.startsWith("原稿") && field.text.length > 2) }
    }

    @Test fun enablingBackupDuringRequestCannotAddRecipient() {
        SmartCleanup.setEnabled(app, true)
        net.response = {
            if (net.writes.size == 1) {
                SmartCleanup.setFallbackProvider(app, "auto")
                429 to ""
            } else 200 to utterance
        }
        ui { select("", 0); start(VoiceMode.DICTATE); recognized() }
        drain()
        assertEquals(listOf("api.groq.com"), net.writes.map { it.host })
    }

    private fun whileWaiting(translate: Boolean, start: Int, end: Int, moveTo: Int, moveEnd: Int = moveTo) {
        val entered = CountDownLatch(1)
        net.response = {
            entered.countDown()
            check(release.await(6, TimeUnit.SECONDS))
            200 to "Please confirm the meeting time next week."
        }
        ui {
            select("甲段，甲段", start, end)
            if (translate) translate() else start(VoiceMode.HELP_WRITE)
            recognized()
        }
        assertTrue("沒有實際送到測試連線", entered.await(6, TimeUnit.SECONDS))
        ui { field.setSelection(moveTo, moveEnd) }
        release.countDown()
        unchanged("甲段，甲段", 1)
    }

    @Test fun translatingIdenticalSelectionCannotOverwriteItsTwin() = whileWaiting(true, 0, 2, 3, 5)
    @Test fun translationWithNoSelectionCannotFollowTheCursor() = whileWaiting(true, 1, 1, 4)
    @Test fun helpWriteMustNotMoveToAnIdenticalSelection() = whileWaiting(false, 0, 2, 3, 5)
    @Test fun helpWriteMustNotFollowACursor() = whileWaiting(false, 1, 1, 4)
    @Test fun helpWriteCannotReplaceNewSelection() = whileWaiting(false, 0, 2, 2, 5)

    @Test fun originalTextFallbackCannotOverwriteIdenticalSecondSelection() {
        val target = Translation.all.first { it.code == "en" }
        ui {
            select("甲段，甲段", 0, 2)
            translate()
            val finish = ime.translationDelivery(utterance, utterance, target, FieldToneHint.Kind.CHAT,
                info.inputType, turns.current)
            field.setSelection(3, 5)
            finish(Result.failure(IllegalStateException("fixture")))
        }
        unchanged("甲段，甲段")
    }

    @Test fun rejectedTranslationFallbackCannotClaimItInsertedTheOriginal() {
        val target = Translation.all.first { it.code == "en" }
        ui {
            select("舊文", 0, 2)
            refuseCommit = true
            translate()
            val finish = ime.translationDelivery(utterance, utterance, target, FieldToneHint.Kind.CHAT,
                info.inputType, turns.current)
            finish(Result.failure(IllegalStateException("fixture")))
            val keyboard = ime.privateField("keyboard") as KeyboardView
            val hint = keyboard.privateField("hint") as android.widget.TextView
            assertEquals(ime.getString(R.string.assistant_text_changed), hint.text.toString())
            assertEquals("舊文", field.text.toString())
        }
        assertEquals(saved, HistoryStore.load(app))
    }

    @Test fun unknownPositionStopsBeforeTransmission() {
        ui {
            select("甲段，甲段", 0, 2)
            reportPosition = false
            keys.onVoiceModeSelected(VoiceMode.HELP_WRITE)
            keys.onOrbTap()
            recognized()
        }
        unchanged("甲段，甲段")
    }

    @Test fun blockedResultCannotRotateEvenAFullHistoryFile() {
        val records = List(HistoryStore.MAX) { HistoryStore.Record(System.currentTimeMillis() - it, "raw-$it", "out-$it") }
        HistoryStore.restore(app, records)
        val file = File(app.filesDir, "history.json")
        val bytes = file.readBytes()
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            info.inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
            recognized()
        }
        unchanged("")
        assertEquals(records, HistoryStore.load(app))
        assertArrayEquals(bytes, file.readBytes())
    }

    @Test fun sendActionIsSeparateFromAutomaticInsertion() {
        val sent = mutableListOf<String>()
        ui {
            field.setOnEditorActionListener { _, action, _ ->
                if (action == EditorInfo.IME_ACTION_SEND) sent += field.text.toString()
                true
            }
            info.imeOptions = EditorInfo.IME_ACTION_SEND
            select("", 0)
            start(VoiceMode.DICTATE)
            recognized()
        }
        drain()
        ui {
            assertTrue(sent.isEmpty())
            assertTrue(field.text.contains("會議時間"))
            keys.onEnter()
            assertEquals(listOf(field.text.toString()), sent)
            assertTrue(ime.getString(R.string.guide_use_3_detail).let {
                it.contains("may send the message immediately") || it.contains("可能直接送出訊息") || it.contains("可能直接发出消息")
            })
        }
    }

    /** 真正啟動鍵盤錄音和服務提示。只隔離系統辨識結果，避免未安裝語言包的錯誤搶先結束測試。 */
    private fun recordThroughHint() {
        CloudASR.setEnabled(app, true)
        SmartCleanup.setCloudRecognitionPreferred(app, true)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            assertNotNull(ime.privateField("activeIntent"))
            (ime.privateField("recognizer") as android.speech.SpeechRecognizer).destroy()
            assertTrue((ime.privateField("cloudRecorder") as CloudRecorder).isActive)
        }
        val displayed = UiDevice.getInstance(inst).wait(Until.hasObject(By.textContains("Groq")), 8000)
        assertTrue("未顯示錄音服務", displayed)
        Thread.sleep(800)
        ui { assertTrue(turns.cancellable) }
    }

    @Test fun confirmedKeyboardRecordingCanReachOnlyItsOriginalService() {
        recordThroughHint()
        ui { recognized() }
        drain()
        val sent = net.writes.single()
        assertTrue(sent.audio)
        assertEquals("api.groq.com", sent.host)
        ui { assertTrue(field.text.isNotBlank()) }
    }

    @Test fun offAndOnAfterHintDiscardsCapturedSamplesImmediately() {
        recordThroughHint()
        ui {
            val recorder = ime.privateField("cloudRecorder") as CloudRecorder
            CloudASR.setEnabled(app, false)
            assertFalse("關閉當下還在錄音", recorder.isActive)
            assertFalse(recorder.hasSamplesToClaim)
            CloudASR.setEnabled(app, true)
            recognized()
        }
        unchanged("")
    }

    @Test fun offAndOnWhileWritingKeyboardAudioCannotReviveTheUpload() {
        val connected = CountDownLatch(1)
        recordThroughHint()
        net.beforeWrite = {
            CloudASR.setEnabled(app, false)
            CloudASR.setEnabled(app, true)
            connected.countDown()
        }
        ui { recognized() }
        assertTrue("沒有走到錄音送出邊界", connected.await(10, TimeUnit.SECONDS))
        unchanged("")
    }

    @Test fun bufferedAudioCannotLeaveAfterCloudIsRestored() {
        val buffered = CountDownLatch(1)
        recordThroughHint()
        net.afterBuffering = {
            CloudASR.setEnabled(app, false)
            CloudASR.setEnabled(app, true)
            buffered.countDown()
        }
        ui { recognized() }
        assertTrue("沒有進入HTTP暫存區", buffered.await(10, TimeUnit.SECONDS))
        unchanged("")
    }

    @Test fun stableBufferedAudioReachesTheAnnouncedProviderOnce() {
        recordThroughHint()
        net.afterBuffering = {}
        ui { recognized() }
        drain()
        val sent = net.writes.single()
        assertTrue(sent.audio)
        assertEquals("api.groq.com", sent.host)
        ui { assertTrue(field.text.isNotBlank()) }
    }

    @Test fun cancellingDoesNotPoisonNextDictationOrUndo() {
        ui {
            select("原稿", 2)
            start(VoiceMode.DICTATE)
            keys.onVoiceCancel()
            assertEquals("原稿", field.text.toString())
            start(VoiceMode.DICTATE)
            recognized()
        }
        drain()
        ui {
            assertTrue(field.text.contains("會議時間"))
            keys.onInsertUndo()
            assertEquals("原稿", field.text.toString())
            keys.onInsertUndo()
            assertEquals("原稿", field.text.toString())
        }
        assertTrue(net.writes.isEmpty())
    }

    @Test fun sameLengthNewSelectionAtSameOffsetsIsNotTheOriginal() {
        ui {
            select("甲段", 0, 2)
            start(VoiceMode.DICTATE)
            select("乙段", 0, 2)
            recognized()
        }
        unchanged("乙段")
    }

    @Test fun unavailableOffsetsForLateTranslationStopThePaste() {
        val target = Translation.all.first { it.code == "en" }
        ui {
            select("原稿", 0, 2)
            translate()
            val finish = ime.translationDelivery(utterance, utterance, target, FieldToneHint.Kind.CHAT,
                info.inputType, turns.current)
            reportPosition = false
            finish(Result.success("sample"))
        }
        unchanged("原稿")
    }

    @Test fun switchingCredentialsAndRestoringTheOriginalStillCancels() {
        ui {
            select("原稿", 2)
            start(VoiceMode.HELP_WRITE)
            SecretStore.save(app, "other-fixture", Provider.GROQ.secretField)
            SecretStore.save(app, "fixture-" + Provider.GROQ.id, Provider.GROQ.secretField)
            recognized()
        }
        unchanged("原稿")
    }

    private fun identicalEditorRestart(restoreOriginal: Boolean) {
        val text = "合成資料"
        lateinit var replacement: EditText
        ui {
            select(text, text.length)
            val oldConnection = requireNotNull(ime.currentInputConnection)
            start(VoiceMode.HELP_WRITE)
            replacement = EditText(activity).apply { setText(text); setSelection(text.length) }
            val newConnection = requireNotNull(replacement.onCreateInputConnection(EditorInfo()))
            val input = ime.onCreateInputMethodInterface()
            input.restartInput(newConnection, info)
            assertSame(newConnection, ime.currentInputConnection)
            if (restoreOriginal) input.restartInput(oldConnection, info)
            recognized()
        }
        unchanged(text)
        ui { assertEquals(text, replacement.text.toString()) }
    }

    @Test fun identicalTextAndOffsetsAreNotEnoughAfterRestartingInAnotherEditor() =
        identicalEditorRestart(restoreOriginal = false)

    @Test fun switchingBackToTheOriginalConnectionCannotReviveAPreviousTurn() =
        identicalEditorRestart(restoreOriginal = true)

    @Test fun cleanupCannotReattachToAnIdenticalInsertionElsewhere() {
        SmartCleanup.setEnabled(app, true)
        ui {
            duplicateAfterCommit = true
            select("", 0)
            start(VoiceMode.DICTATE)
            recognized()
        }
        drain()
        assertEquals(0, net.writes.size)
        ui {
            val copies = field.text.toString().split("|")
            assertEquals(2, copies.size)
            assertTrue(copies.first().isNotEmpty())
            assertEquals(copies.first(), copies.last())
        }
    }

    @Test fun refusingTheEditRangeDoesNotInsertADuplicateParagraph() {
        ui {
            refuseRange = true
            select("第一段\n第二段", 1)
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.PARAGRAPH)
            recognized()
        }
        unchanged("第一段\n第二段", 1)
        assertTrue("插入失敗不應寫入歷史", saved == HistoryStore.load(app))
    }

    @Test fun failedRewriteDoesNotDeleteTheOriginal() {
        ui {
            refuseCommit = true
            select("原稿", 1)
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.ALL)
            recognized()
        }
        unchanged("原稿", 1)
        assertTrue("插入失敗不應寫入歷史", saved == HistoryStore.load(app))
    }

    private fun failedInsert(mode: VoiceMode, translation: Boolean = false) {
        if (translation) net.response = { 200 to "Please confirm the meeting time next week." }
        ui {
            refuseCommit = true
            select("甲段", 0, 2)
            if (translation) translate() else start(mode)
            recognized()
        }
        unchanged("甲段", 1)
        assertTrue("插入失敗不應寫入歷史", saved == HistoryStore.load(app))
        ui { assertNull(ime.privateField("voiceUndo")) }
    }

    @Test fun failedTranslationIsNotRecordedAsInserted() = failedInsert(VoiceMode.DICTATE, translation = true)
    @Test fun failedHelpWriteIsNotRecordedAsInserted() = failedInsert(VoiceMode.HELP_WRITE)
    @Test fun failedSelectionEditIsNotRecordedAsInserted() = failedInsert(VoiceMode.DICTATE)

    @Test fun stopBeforeThePromptFrameNeverStartsACloudUpload() {
        CloudASR.setEnabled(app, true)
        SmartCleanup.setCloudRecognitionPreferred(app, true)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            assertTrue((ime.privateField("cloudRecorder") as CloudRecorder).isActive)
            Thread.sleep(650)
            keys.onOrbTap()
            recognized()
        }
        unchanged("")
        assertFalse((ime.privateField("cloudRecorder") as CloudRecorder).hasSamplesToClaim)
    }

    // 以下只用本機示範文字，透過原來的錄音、組請求與交付流程。
    private val view get() = ime.privateField("keyboard") as KeyboardView
    private val hintText get() = (view.privateField("hint") as android.widget.TextView).text.toString()
    private val connection get() = requireNotNull(ime.currentInputConnection)
    private fun turn() = turns.start(TurnSnapshot(KeyboardMode.Dictate, VoiceMode.DICTATE))
    private fun give(text: String, id: Int) {
        turns.stopped(id)
        ime.javaClass.getDeclaredMethod("deliver", String::class.java, Int::class.javaPrimitiveType)
            .apply { isAccessible = true }.invoke(ime, text, id)
    }

    @Test fun reviewParagraphRequestExcludesUnicodeNeighbours() {
        ui {
            select("甲段\u2029乙段", 1)
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.PARAGRAPH)
            recognized()
        }
        drain()
        val sent = net.writes.single().body
        assertTrue("須含甲段且不含乙段", "甲段" in sent && "乙段" !in sent)
        ui { assertEquals("這是一段測試文字\u2029乙段", field.text.toString()) }
    }

    @Test fun reviewShortWindowHasBothCarriageReturnBoundaries() {
        ui {
            select("前段\r甲乙\r後段", 4)
            beforeLimit = 2
            afterLimit = 2
            start(VoiceMode.SPEAK_TO_EDIT, EditScope.PARAGRAPH)
            recognized()
        }
        drain()
        val body = net.writes.single().body
        assertTrue("甲乙" in body && "前段" !in body && "後段" !in body)
        ui { assertEquals("前段\r這是一段測試文字\r後段", field.text.toString()) }
    }

    private fun refuseThenType(scope: EditScope) {
        ui {
            select("第一段\n第二段", 1)
            refuseCommit = true
            start(VoiceMode.SPEAK_TO_EDIT, scope)
            recognized()
        }
        unchanged("第一段\n第二段", 1)
        ui {
            val selection = field.selectionStart to field.selectionEnd
            refuseCommit = false
            keys.onInsert("x")
            assertEquals("第x一段\n第二段", field.text.toString())
            assertEquals(1 to 1, selection)
        }
    }
    @Test fun reviewRejectedWholeRewriteRestoresCursor() = refuseThenType(EditScope.ALL)
    @Test fun reviewRejectedParagraphRestoresCursor() = refuseThenType(EditScope.PARAGRAPH)

    private fun filteredTranslation(selected: Boolean, fallback: Boolean) {
        ui {
            select(if (selected) "AB" else "OK", if (selected) 0 else 2, 2)
            // 長度已滿，或宿主回覆接受卻沒有改變選取。
            if (selected) ignoreCommit = true else field.filters = arrayOf(android.text.InputFilter.LengthFilter(2))
            val target = Translation.all.first { it.code == "en" }
            val id = turns.start(TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.DICTATE))
            turns.stopped(id)
            val done = ime.translationDelivery(utterance, "OK", target, FieldToneHint.Kind.CHAT, info.inputType, id)
            done(if (fallback) Result.failure(IllegalStateException("fixture")) else Result.success("OK"))
            val undo = ime.privateField("voiceUndo")
            ignoreCommit = false
            keys.onInsertUndo()
            assertEquals(if (selected) "AB" else "OK", field.text.toString())
            assertNull("被欄位擋下不能提供復原", undo)
        }
        drain()
        assertEquals(saved, HistoryStore.load(app))
    }

    @Test fun reviewFilteredTranslationNeverDeletesOriginal() = filteredTranslation(false, false)
    @Test fun reviewTranslationFallbackCannotUndoOldText() = filteredTranslation(false, true)
    @Test fun reviewSameLengthFilterDoesNotOfferUndo() = filteredTranslation(true, false)

    @Test fun reviewFilteredWritingNeverDeletesOriginal() {
        net.response = { 200 to "這是一段測試文字" }
        val existing = "這是一段測試文字"
        ui {
            select(existing, existing.length)
            field.filters = arrayOf(android.text.InputFilter.LengthFilter(existing.length))
            start(VoiceMode.HELP_WRITE)
            recognized()
        }
        unchanged(existing, 1)
        ui {
            val undo = ime.privateField("voiceUndo")
            keys.onInsertUndo()
            assertEquals(existing, field.text.toString())
            assertNull(undo)
        }
        assertEquals(saved, HistoryStore.load(app))
    }

    @Test fun reviewRefusedUndoKeepsInsertedAndCursor() {
        ui {
            select("新文", 2)
            ime.javaClass.getDeclaredField("voiceUndo").apply { isAccessible = true }
                .set(ime, VoiceUndo("新文", "舊文", 2))
            refuseCommit = true
            keys.onInsertUndo()
            assertEquals("新文", field.text.toString())
            assertEquals(2 to 2, field.selectionStart to field.selectionEnd)
        }
    }

    private fun cleanup(refuseSelection: Boolean, refuseText: Boolean) {
        ui {
            select("原稿，後段", 5)
            val chain = CorrectionChain()
            val first = chain.add("原稿")
            chain.add("後段", "，")
            refuseRange = refuseSelection
            refuseCommit = refuseText
            val applied = chain.swap(FieldExit(FieldTracker()) { connection }.here(), first, "新稿")
            val expected = !refuseSelection && !refuseText
            assertEquals(if (expected) "新稿，後段" else "原稿，後段", field.text.toString())
            assertEquals(5 to 5, field.selectionStart to field.selectionEnd)
            assertEquals(expected, applied)
            assertEquals(expected, chain.entries.first().done)
        }
    }
    @Test fun reviewCleanupRefusedSelectionLeavesOriginal() = cleanup(true, false)
    @Test fun reviewCleanupRefusedCommitLeavesOriginal() = cleanup(false, true)
    @Test fun reviewCleanupRetainsLaterPrefix() = cleanup(false, false)

    @Test fun reviewSecretBackspaceUpdatesZhuyinWithoutReadingField() {
        ui {
            select("", 0)
            HantInput.setUsesPinyin(app, false)
            info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            beforeReads = 0
            keys.onSurfaceChanged(KeyboardView.Surface.HANT)
            keys.onCompose('ㄋ')
            keys.onCompose('ㄧ')
            val composing = ime.privateField("ime") as ImeSession
            assertEquals("ㄋㄧ", composing.preedit)
            keys.onDelete()
            assertEquals("ㄋ", composing.preedit)
            keys.onDelete()
            assertTrue(composing.isEmpty)
            assertEquals("", field.text.toString())
            assertEquals(0, beforeReads)
            assertNull(ime.privateField("lastDeleted"))
        }
    }

    @Test fun reviewNumberFieldCanLeaveEditScope() {
        ui {
            info.inputType = InputType.TYPE_CLASS_NUMBER
            select("1234", 4)
            beforeReads = 0
            keys.onVoiceModeSelected(VoiceMode.SPEAK_TO_EDIT)
            keys.onEditScopePicked(EditScope.PARAGRAPH)
            if (view.isScopePickerVisible()) keys.onOrbTap()
            assertFalse(view.isScopePickerVisible())
            assertEquals(VoiceMode.DICTATE, ime.privateField("voiceMode"))
            assertEquals(0, beforeReads)
            assertFalse(turns.cancellable)
        }
        unchanged("1234")
    }

    @Test fun reviewNoEnterActionDoesNotPromiseSend() {
        ui {
            info.imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_ENTER_ACTION
            var sends = 0
            field.setOnEditorActionListener { _, action, _ ->
                if (action == EditorInfo.IME_ACTION_SEND) sends++
                true
            }
            val label = ime.javaClass.getDeclaredMethod("enterLabel", EditorInfo::class.java)
                .apply { isAccessible = true }.invoke(ime, info)
            keys.onEnter()
            assertEquals(0, sends)
            assertEquals(ime.getString(R.string.key_return), label)
        }
    }

    private fun failedHint(mode: VoiceMode) {
        if (mode == VoiceMode.ASK_ANYTHING)
            net.response = { 200 to """{"action":"replace","text":"修訂內容"}""" }
        failedInsert(mode)
        ui { assertEquals(ime.getString(R.string.assistant_text_changed), hintText) }
    }

    @Test fun reviewSelectionEditFailureVisible() = failedHint(VoiceMode.DICTATE)
    @Test fun reviewWritingFailureVisible() = failedHint(VoiceMode.HELP_WRITE)
    @Test fun reviewAskReplaceFailureVisible() = failedHint(VoiceMode.ASK_ANYTHING)

    @Test fun reviewRejectedAnswerIsStillAvailable() {
        ui {
            select("", 0)
            refuseCommit = true
            view.showAnswerCard("示範答案")
            keys.onAnswerInsert("示範答案")
            assertTrue(view.isAnswerCardVisible())
            assertEquals("示範答案", view.privateField("answerContent"))
            refuseCommit = false
            keys.onAnswerInsert("示範答案")
            assertEquals("示範答案", field.text.toString())
            assertFalse(view.isAnswerCardVisible())
        }
    }

    @Test fun reviewLeaveVoiceBeforeLanguageResponseStopsRecorder() {
        CloudASR.setEnabled(app, true)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            assertNull(ime.privateField("activeIntent"))
            val recorder = ime.privateField("cloudRecorder") as CloudRecorder
            assertTrue(recorder.isActive)
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            assertFalse("提示已消失仍在錄音", recorder.isActive)
            assertFalse(turns.cancellable)
            recognized()
        }
        unchanged("")
    }

    @Test fun reviewLeavingVoiceAfterHintRevokesAudio() {
        recordThroughHint()
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.HANT)
            keys.onSurfaceChanged(KeyboardView.Surface.VOICE)
            recognized()
        }
        unchanged("")
        val recorder = ime.privateField("cloudRecorder") as CloudRecorder
        assertFalse(recorder.isActive)
        assertFalse(recorder.hasSamplesToClaim)
    }

    @Test fun reviewTypingAfterStopCannotReleaseBufferedAudio() {
        recordThroughHint()
        val buffered = CountDownLatch(1)
        net.afterBuffering = {
            ui { keys.onSurfaceChanged(KeyboardView.Surface.EN) }
            buffered.countDown()
        }
        ui { recognized() }
        assertTrue(buffered.await(10, TimeUnit.SECONDS))
        unchanged("")
    }

    @Test fun reviewHiddenHintRevokesAudio() {
        recordThroughHint()
        ui {
            val hint = view.privateField("hint") as View
            val was = hint.visibility
            try {
                hint.visibility = View.GONE
                recognized()
            } finally {
                hint.visibility = was
            }
        }
        unchanged("")
    }

    @Test fun reviewHiddenWindowRevokesAudioBeforeFinish() {
        recordThroughHint()
        ui { ime.onWindowHidden(); recognized() }
        unchanged("")
    }

    @Test fun reviewChatEndpointAudioIsCountedAndNotRetained() {
        val fake = net.connect(java.net.URL("https://example.invalid/compatible-mode/v1/chat/completions"))
        fake.outputStream.use { it.write("""{"messages":[{"content":[{"type":"input_audio","input_audio":{"data":"data:audio/wav;base64,AAAA"}}]}]}""".toByteArray()) }
        assertTrue(net.writes.single().audio)
        assertTrue(net.writes.single().body.isEmpty())
    }

    private fun queuedHistory(privateAtStart: Boolean, clear: Boolean, writing: Boolean = false) {
        assertTrue(HistoryStore.clear(app))
        if (privateAtStart) HistoryStore.applyRetention(app, HistoryRetention.NONE)
        val worker = ime.privateField("cloudWorker") as ExecutorService
        val entered = CountDownLatch(1)
        worker.submit { entered.countDown(); check(release.await(15, TimeUnit.SECONDS)) }
        assertTrue(entered.await(5, TimeUnit.SECONDS))
        ui {
            select("", 0)
            if (writing) { start(VoiceMode.HELP_WRITE); recognized() }
            else give(utterance, turn())
        }
        awaitCondition("尚未插入示範句") {
            var inserted = false
            ui { inserted = field.text.isNotEmpty() && !turns.cancellable }
            inserted
        }
        if (clear) assertTrue(HistoryStore.clear(app)) else HistoryStore.applyRetention(app, HistoryRetention.DAY)
        release.countDown()
        drain()
        assertTrue("排隊的口述回寫", HistoryStore.load(app).isEmpty())
    }
    @Test fun reviewPrivateQueueCannotBeSavedAfterOptIn() = queuedHistory(true, false)
    @Test fun reviewClearAllInvalidatesQueuedDictation() = queuedHistory(false, true)
    @Test fun reviewClearAllInvalidatesQueuedWriting() = queuedHistory(false, true, true)

    @Test fun reviewRecordingStartedInPrivateModeStaysPrivate() {
        HistoryStore.applyRetention(app, HistoryRetention.NONE)
        ui {
            select("", 0)
            val id = turn()
            HistoryStore.applyRetention(app, HistoryRetention.FOREVER)
            give(utterance, id)
        }
        drain()
        ui { assertTrue(field.text.contains("會議時間")) }
        assertTrue(HistoryStore.load(app).isEmpty())
    }

    private fun consecutive(reverse: Boolean, context: Boolean) {
        SmartCleanup.setIncludeAppContext(app, context)
        ui {
            select("稿", 1)
            val first = turn()
            turns.stopped(first)
            val second = turn()
            if (reverse) {
                give("乙段", second)
                assertEquals("後段不能超車", "稿", field.text.toString())
                give("甲段", first)
            } else {
                give("甲段", first)
                ime.onUpdateSelection(1, 1, field.selectionStart, field.selectionEnd, -1, -1)
                assertTrue("插入前段不該取消後段", turns.isLive(second))
                give("乙段", second)
            }
            assertEquals("稿甲段乙段", field.text.toString())
        }
        drain()
        assertEquals(listOf("乙段", "甲段"), HistoryStore.load(app).take(2).map { it.raw })
    }
    private fun translationThenDictation(fail: Boolean, reverse: Boolean) {
        val target = Translation.all.first { it.code == "en" }
        ui {
            select("稿", 1)
            val first = turns.start(TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.DICTATE))
            turns.stopped(first)
            val done = ime.translationDelivery("原句", "原句", target, FieldToneHint.Kind.CHAT, info.inputType, first)
            val next = turn()
            if (reverse) {
                give("乙段", next)
                assertEquals("翻譯還在處理，下一句不能超車", "稿", field.text.toString())
            }
            done(if (fail) Result.failure(java.net.UnknownHostException()) else Result.success("譯句"))
            if (!reverse) {
                ime.onUpdateSelection(1, 1, field.selectionStart, field.selectionEnd, -1, -1)
                assertTrue("上一句翻譯不該取消下一句", turns.isLive(next))
                give("乙段", next)
            }
            assertEquals((if (fail) "稿原句" else "稿譯句") + "乙段", field.text.toString())
        }
        drain()
        assertEquals(listOf("乙段", "原句"), HistoryStore.load(app).take(2).map { it.raw })
    }

    @Test fun reviewTranslationCannotCancelDictation() = translationThenDictation(false, false)
    @Test fun reviewFailedTranslationCannotCancelDictation() = translationThenDictation(true, false)
    @Test fun reviewDictationWaitsForPreviousTranslation() = translationThenDictation(false, true)

    @Test fun reviewWritingFollowedByDictationKeepsBoth() {
        val sent = CountDownLatch(1)
        net.afterBuffering = {}
        net.response = {
            sent.countDown()
            check(release.await(10, TimeUnit.SECONDS))
            200 to "甲段"
        }
        ui { select("稿", 1); start(VoiceMode.HELP_WRITE); recognized() }
        assertTrue(sent.await(5, TimeUnit.SECONDS))
        var next = 0
        ui { next = turn() }
        release.countDown()
        awaitCondition("前段寫回") {
            var inserted = false
            ui { inserted = field.text.toString() == "稿甲段" }
            inserted
        }
        ui {
            ime.onUpdateSelection(1, 1, field.selectionStart, field.selectionEnd, -1, -1)
            assertTrue("寫作結果不該取消下一句", turns.isLive(next))
            give("乙段", next)
        }
        unchanged("稿甲段乙段", 1)
    }

    private fun dictationThenAssistant(writing: Boolean, reverse: Boolean) {
        val target = Translation.all.first { it.code == "en" }
        net.afterBuffering = {}
        net.response = {
            check(release.await(10, TimeUnit.SECONDS))
            200 to "Please confirm the meeting time."
        }
        ui {
            select("示範", 2)
            val first = turn()
            turns.stopped(first)
            val next = turns.start(if (writing) TurnSnapshot(KeyboardMode.Dictate, VoiceMode.HELP_WRITE)
                else TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.DICTATE))
            if (reverse) give(utterance, next)
            give("前句", first)
            ime.onUpdateSelection(2, 2, field.selectionStart, field.selectionEnd, -1, -1)
            assertTrue("同一欄的第一段不該終止下一段", turns.isLive(next))
            if (!reverse) give(utterance, next)
        }
        release.countDown()
        drain()
        val call = net.writes.single()
        assertTrue(utterance in call.body)
        assertFalse("不可把前一段晚到的文字當成新脈絡送出", "前句" in call.body)
        if (writing) assertTrue("只帶開始時的前文", "示範" in call.body)
        ui { assertEquals("示範前句Please confirm the meeting time.", field.text.toString()) }
    }

    @Test fun reviewDictationBeforeWritingKeepsOriginalContext() = dictationThenAssistant(true, false)
    @Test fun reviewDelayedDictationBeforeWritingKeepsOriginalContext() = dictationThenAssistant(true, true)
    @Test fun reviewDictationBeforeTranslationKeepsBoth() = dictationThenAssistant(false, false)
    @Test fun reviewDelayedDictationBeforeTranslationKeepsBoth() = dictationThenAssistant(false, true)

    @Test fun reviewFirstResultCannotCancelSecond() = consecutive(false, false)
    @Test fun reviewDelayedFirstResultStillGoesFirst() = consecutive(true, false)
    @Test fun reviewFirstResultWithContextCannotCancelSecond() = consecutive(false, true)

    @Test fun reviewNoExtractedTextStillAllowsLocalPlainCursor() {
        ui {
            select("前後", 1)
            reportPosition = false
            val surrounding = connection.getSurroundingText(32, 32, 0)
            assertEquals(1, requireNotNull(surrounding).offset + surrounding.selectionStart)
            start(VoiceMode.DICTATE)
            recognized()
        }
        drain()
        ui {
            val result = field.text.toString()
            assertTrue(result.startsWith("前請確認") && result.endsWith("後"))
        }
        assertTrue(net.writes.isEmpty())
    }

    @Test fun reviewNoPositionNeverClaimsSelectionWasCancelled() {
        ui {
            select("前後", 1)
            reportPosition = false
            hideSurrounding = true
            keys.onVoiceModeSelected(VoiceMode.DICTATE)
            keys.onOrbTap()
            assertFalse(turns.cancellable)
            assertNotEquals(ime.getString(R.string.assistant_selection_gone), hintText)
            assertTrue(hintText.isNotBlank())
        }
        unchanged("前後")
    }

    private fun mismatchedText(selected: Boolean) {
        ui {
            select("原稿", if (selected) 0 else 2, 2)
            // 模擬宿主部分查詢仍指到上一個欄位。回傳長度和游標完全吻合，內容不同。
            if (selected) staleSelection = "前欄" else stalePrefix = "前欄"
            keys.onVoiceModeSelected(VoiceMode.HELP_WRITE)
            keys.onOrbTap()
            recognized()
        }
        drain()
        assertTrue("欄位文字對不上，不能把別欄的選取或前文送走", net.writes.isEmpty())
        ui { assertEquals("原稿", field.text.toString()) }
    }

    @Test fun reviewStaleSelectionCannotLeaveThisField() = mismatchedText(true)
    @Test fun reviewStalePrefixCannotLeaveThisField() = mismatchedText(false)

    @Test fun reviewReusedConnectionCannotSendAPreviousRequest() {
        ui {
            select("原稿", 2)
            start(VoiceMode.HELP_WRITE)
            ime.onCreateInputMethodInterface().restartInput(connection, info)
            recognized()
        }
        unchanged("原稿")
    }

    @Test fun reviewChangedFieldCannotReuseEnglishSuggestions() {
        ui {
            select("test", 4)
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            keys.onInsert("i")
        }
        inst.waitForIdleSync()
        ui {
            assertNotNull("一般欄應可取得拼字服務", ime.privateField("englishSuggester"))
            info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            ime.onCreateInputMethodInterface().startInput(connection, info)
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            keys.onInsert("x")
        }
        inst.waitForIdleSync()
        ui { assertNull(ime.privateField("englishSuggester")) }
    }

    @Test fun reviewSettingsLinkFromMissingProviderReachesSmartSection() {
        SecretStore.delete(app, Provider.GROQ.secretField)
        SmartCleanup.setEnabled(app, true)
        ui {
            select("示範草稿", 4)
            keys.onVoiceModeSelected(VoiceMode.HELP_WRITE)
            keys.onOrbTap()
        }
        val device = UiDevice.getInstance(inst)
        val button = device.wait(Until.findObject(By.text(java.util.regex.Pattern.compile("去設定|去设置|Open settings"))), 5000)
        assertNotNull("缺少可操作的去設定按鈕", button)
        ui { assertFalse(turns.cancellable) }
        requireNotNull(button).click()
        assertTrue("按鈕需直接到智慧整理", device.wait(Until.hasObject(By.desc("smartToggle")), 8000))
        assertTrue(device.findObject(By.desc("tab:2")).isSelected)
        assertTrue(net.writes.isEmpty())
    }

    @Test fun reviewSettingsLinkStartsWithTheCompleteSmartHeading() {
        SecretStore.delete(app, Provider.GROQ.secretField)
        SmartCleanup.setEnabled(app, true)
        ui {
            select("示範草稿", 4)
            keys.onVoiceModeSelected(VoiceMode.HELP_WRITE)
            keys.onOrbTap()
            assertFalse(turns.cancellable)
        }
        val device = UiDevice.getInstance(inst)
        val action = By.text(java.util.regex.Pattern.compile("去設定|去设置|Open settings"))
        requireNotNull(device.wait(Until.findObject(action), 5000)).click()
        assertTrue(device.wait(Until.hasObject(By.desc("smartToggle")), 8000))
        // 等輸入法收起、視窗重排，再檢查使用者實際看到的第一行。
        device.waitForIdle(2500)
        inst.waitForIdleSync()
        ui {
            val toggle = activity.viewByDescription("smartToggle")
            val column = toggle.parent as ViewGroup
            val heading = column.getChildAt(column.indexOfChild(toggle) - 1) as android.widget.TextView
            val page = column.parent as android.widget.ScrollView
            assertEquals(activity.getString(R.string.smart_title), heading.text.toString())
            val gap = (heading.top + heading.totalPaddingTop - page.scrollY) / activity.resources.displayMetrics.density
            val where = "標題前留白 ${gap}dp，上一節露出 ${heading.top - page.scrollY}px"
            assertTrue("不應有上一節的殘字，$where", heading.top <= page.scrollY)
            assertTrue("智慧整理標題應完整出現在頁首，$where", gap in 8f..24f)
            assertTrue("標題、開關都要看得完整", toggle.bottom <= page.scrollY + page.height)
            assertTrue(activity.viewByDescription("tab:2").isSelected)
        }
        assertTrue(net.writes.isEmpty())
    }

    @Test fun reviewRecordingStartsWithVisibleControlsAfterViewRebuild() {
        recordThroughHint()
        ui {
            val before = turns.current
            val config = android.content.res.Configuration(ime.resources.configuration)
            config.screenWidthDp = if (config.screenWidthDp < 600) 802 else 390
            ime.onConfigurationChanged(config)
            assertTrue("同一個輸入框重建後應保有錄音", turns.accepts(before) && turns.cancellable)
            assertTrue((ime.privateField("cloudRecorder") as CloudRecorder).isActive)
            assertTrue("重建後須保留錄音去向", hintText.contains("Groq"))
            keys.onVoiceCancel()
        }
        unchanged("")
    }

    @Test fun reviewPendingTranslationSurvivesFoldAsExplicitPreviewOnly() {
        val target = Translation.all.first { it.code == "en" }
        ui {
            select("示範", 2)
            val id = turns.start(TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.DICTATE))
            turns.stopped(id)
            val finish = ime.translationDelivery(utterance, utterance, target, FieldToneHint.Kind.CHAT, info.inputType, id)
            val config = android.content.res.Configuration(ime.resources.configuration)
            config.screenWidthDp = 802
            ime.onConfigurationChanged(config)
            val other = EditText(activity).apply { setText("示範"); setSelection(2) }
            ime.onCreateInputMethodInterface().restartInput(requireNotNull(other.onCreateInputConnection(EditorInfo())), info)
            ime.onStartInputView(info, true)
            finish(Result.success("Please check next week."))
            assertEquals("示範", field.text.toString())
            assertEquals("示範", other.text.toString())
            assertTrue("畫面重建後譯文必須可以找回", view.isAnswerCardVisible())
            assertEquals("Please check next week.", view.privateField("answerContent"))
            keys.onAnswerInsert("Please check next week.")
            assertEquals("示範Please check next week.", other.text.toString())
        }
    }

    @Test fun reviewFoldTranslationAfterTheViewWasFinished() = foldAndReconnect(early = false)
    @Test fun reviewFoldTranslationBeforeTheViewReconnects() = foldAndReconnect(early = true)
    @Test fun reviewFoldTranslationNeverFollowsAChangedField() = foldAndReconnect(early = true, elsewhere = true)

    private fun foldAndReconnect(early: Boolean, elsewhere: Boolean = false) {
        val target = Translation.all.first { it.code == "en" }
        ui {
            select("示範", 2)
            val id = turns.start(TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.DICTATE))
            turns.stopped(id)
            val finish = ime.translationDelivery(utterance, utterance, target, FieldToneHint.Kind.CHAT, info.inputType, id)
            ime.onConfigurationChanged(android.content.res.Configuration(ime.resources.configuration).apply { screenWidthDp = 804 })
            ime.onFinishInputView(true)
            ime.onWindowHidden()
            ime.onFinishInput()
            assertFalse("新連線不能沿用舊權限", turns.isLive(id))
            val translated = "Please confirm by Monday."
            if (early) finish(Result.success(translated))
            val other = EditText(activity).apply { setText("示範"); setSelection(2) }
            if (elsewhere) info.fieldId += 1
            ime.onCreateInputMethodInterface().startInput(requireNotNull(other.onCreateInputConnection(EditorInfo())), info)
            ime.onStartInputView(info, false)
            if (!early) finish(Result.success(translated))
            assertEquals("示範", field.text.toString())
            assertEquals("示範", other.text.toString())
            assertEquals(2, other.selectionStart)
            if (elsewhere) assertFalse("不能把譯文顯示在新欄位", view.isAnswerCardVisible())
            else {
                assertTrue("原來的欄位只顯示預覽", view.isAnswerCardVisible())
                assertEquals(translated, view.privateField("answerContent"))
                keys.onAnswerInsert(translated)
                assertEquals("示範$translated", other.text.toString())
                keys.onAnswerDismiss()
                assertFalse("不可留下第二份預覽", view.isAnswerCardVisible())
            }
        }
        unchanged("示範")
    }

    @Test fun reviewQueuedAudioBeforeFirstFrameCannotSurviveSurfaceChange() {
        CloudASR.setEnabled(app, true)
        SmartCleanup.setCloudRecognitionPreferred(app, true)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            (ime.privateField("recognizer") as android.speech.SpeechRecognizer).destroy()
            assertTrue((ime.privateField("cloudRecorder") as CloudRecorder).isActive)
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
        }
        Thread.sleep(800)
        ui { recognized() }
        unchanged("")
    }

    private fun leaveDuringTranslation(switch: Boolean) {
        val original = listOf(HistoryStore.Record(System.currentTimeMillis() - 800L, "已確認", "已確認", 1))
        HistoryStore.restore(app, original)
        val file = File(app.filesDir, "history.json")
        val old = file.readBytes()
        val sent = CountDownLatch(1)
        val answered = CountDownLatch(1)
        net.afterBuffering = {}
        net.response = {
            sent.countDown()
            check(release.await(10, TimeUnit.SECONDS))
            answered.countDown()
            200 to "Please check next week."
        }
        ui {
            select("示範", 2)
            translate()
            recognized()
        }
        assertTrue("測試服務要先收到要求", sent.await(6, TimeUnit.SECONDS))
        assertTrue(utterance in net.writes.single().body)
        lateinit var other: EditText
        ui {
            if (switch) {
                info.fieldId += 1
                val next = EditText(activity).apply { setText("另一格"); selectAll() }
                other = next
                ime.onCreateInputMethodInterface().startInput(requireNotNull(next.onCreateInputConnection(EditorInfo())), info)
                ime.onStartInputView(info, false)
            } else {
                ime.onFinishInputView(false)
                ime.onWindowHidden()
                ime.onStartInputView(info, true)
            }
            assertFalse(turns.cancellable)
        }
        release.countDown()
        assertTrue(answered.await(5, TimeUnit.SECONDS))
        unchanged("示範", requests = 1)
        ui {
            if (switch) {
                assertEquals("另一格", other.text.toString())
                assertTrue(other.hasSelection())
                assertFalse("不可跟到另一欄", view.isAnswerCardVisible())
            } else {
                assertTrue("回到同一欄位要能手動找回原話", view.isAnswerCardVisible())
                assertEquals(utterance, view.privateField("answerContent"))
            }
        }
        assertEquals("未插入的翻譯不能增加歷史", original, HistoryStore.load(app))
        assertArrayEquals("未插入的翻譯不能改寫歷史檔", old, file.readBytes())
    }

    @Test fun reviewTranslationDuringSwitchLeavesHistoryUnchanged() = leaveDuringTranslation(true)
    @Test fun reviewTranslationDuringHideKeepsOnlyTheOriginalCard() = leaveDuringTranslation(false)

    @Test fun reviewBufferedTranslationIsRevokedAtWindowHide() {
        val reached = CountDownLatch(1)
        net.response = { 200 to "Please check next week." }
        net.afterBuffering = {
            ui { ime.onWindowHidden() }
            reached.countDown()
        }
        ui { select("", 0); translate(); recognized() }
        assertTrue(reached.await(8, TimeUnit.SECONDS))
        unchanged("")
    }

    @Test fun reviewRefusedEnglishSuggestionRetainsWordAndCaret() {
        ui {
            select("draft", 5)
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            refuseCommit = true
            ime.javaClass.getDeclaredMethod("pickEnglishSuggestion", String::class.java)
                .apply { isAccessible = true }.invoke(ime, "drafts")
            assertEquals("draft", field.text.toString())
            assertEquals(5 to 5, field.selectionStart to field.selectionEnd)
        }
    }

    @Test fun reviewFilterCannotPretendCleanupWasApplied() {
        ui {
            select("原稿", 2)
            val chain = CorrectionChain()
            val first = chain.add("原稿")
            ignoreCommit = true
            assertFalse(chain.swap(FieldExit(FieldTracker()) { connection }.here(), first, "新稿"))
            assertEquals("原稿", field.text.toString())
            assertFalse(chain.entries.single().done)
            assertEquals(2 to 2, field.selectionStart to field.selectionEnd)
        }
    }

    @Test fun reviewTruncatedCleanupDoesNotDestroyOriginal() {
        ui {
            select("原稿", 2)
            field.filters = arrayOf(android.text.InputFilter.LengthFilter(2))
            val chain = CorrectionChain()
            val first = chain.add("原稿")
            assertFalse(chain.swap(FieldExit(FieldTracker()) { connection }.here(), first, "潤飾後的完整句子"))
            assertEquals("原稿", field.text.toString())
            assertEquals(2 to 2, field.selectionStart to field.selectionEnd)
        }
    }

    @Test fun reviewIncompleteCustomAfterLocalTranslation() {
        val target = Translation.all.first { it.code == "en" }
        SmartCleanup.setProvider(app, Provider.CUSTOM)
        app.getSharedPreferences("smart", 0).edit().remove("customEndpoint").remove("customModel").commit()
        SecretStore.save(app, "fixture", Provider.CUSTOM.secretField)
        val reason = ime.getString(R.string.assistant_custom_incomplete, SmartCleanup.shortName(ime, Provider.CUSTOM))
        assertEquals(reason, Translation.customIncompleteHint(ime))
        ui {
            select("", 0)
            val id = turns.start(TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.DICTATE))
            turns.stopped(id)
            ime.translationDelivery(utterance, utterance, target, FieldToneHint.Kind.CHAT, info.inputType, id)(
                Result.success("Confirm the time"))
            assertEquals("Confirm the time", field.text.toString())
            ime.onUpdateSelection(0, 0, field.length(), field.length(), -1, -1)
            ime.javaClass.getDeclaredMethod("refreshContext").apply { isAccessible = true }.invoke(ime)
            assertEquals(reason, hintText)
        }
    }

    @Test fun reviewTranslationFailureOutlivesAskModeAndSelectionUpdates() {
        val target = Translation.all.first { it.code == "en" }
        ui {
            select("", 0)
            keys.onVoiceModeSelected(VoiceMode.ASK_ANYTHING)
            val id = turns.start(TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.ASK_ANYTHING))
            turns.stopped(id)
            val failure = java.io.IOException()
            ime.translationDelivery(utterance, utterance, target, FieldToneHint.Kind.CHAT, info.inputType, id)(Result.failure(failure))
            assertEquals(utterance, field.text.toString())
            ime.onUpdateSelection(0, 0, utterance.length, utterance.length, -1, -1)
            ime.javaClass.getDeclaredMethod("refreshContext").apply { isAccessible = true }.invoke(ime)
            assertEquals(ime.getString(R.string.assistant_translate_failed, AssistantErrors.detail(ime, failure)), hintText)
        }
    }

    private val phoneLabel = java.util.regex.Pattern.compile("這次用手機語音\\s+可能會連網|本次用手机语音\\s+可能会联网|Use phone once\\s+May go online")
    private fun View.phoneChoice(): View? = when {
        this is android.widget.Button && phoneLabel.matcher(text).matches() -> this
        this is ViewGroup -> (0 until childCount).firstNotNullOfOrNull { getChildAt(it).phoneChoice() }
        else -> null
    }

    @Test fun reviewOnlyExplicitPhoneChoiceSkipsAllConfiguredCloudWorkOnce() {
        SecretStore.delete(app, Provider.GROQ.secretField)
        SmartCleanup.setEnabled(app, true)
        SmartCleanup.setIncludeAppContext(app, true)
        CloudASR.setEnabled(app, true)
        ui {
            select("示範", 2)
            keys.onVoiceModeSelected(VoiceMode.DICTATE)
            keys.onOrbTap()
            assertFalse(turns.cancellable)
            assertFalse((ime.privateField("cloudRecorder") as CloudRecorder).isActive)
        }
        val device = UiDevice.getInstance(inst)
        val choice = device.wait(Until.findObject(By.text(phoneLabel)), 4000)
        assertNotNull("必須讓使用者明選，不能自行改送", choice)
        ui {
            assertTrue(requireNotNull(view.phoneChoice()).performClick())
            assertTrue(turns.cancellable)
            assertFalse((ime.privateField("cloudRecorder") as CloudRecorder).isActive)
            assertNull(ime.privateField("cloudProvider"))
            assertNull(turns.snapshot(turns.current)?.editor?.before)
            recognized()
        }
        drain()
        ui {
            assertTrue(field.text.toString().startsWith("示範請確認"))
            assertEquals(Provider.GROQ, SmartCleanup.provider(app))
            assertTrue(CloudASR.enabled(app) && SmartCleanup.enabled(app) && SmartCleanup.includeAppContext(app))
            keys.onOrbTap()
            assertFalse("第二段不得沿用", turns.cancellable)
            assertTrue(requireNotNull(view.phoneChoice()).isShown)
        }
        assertTrue(net.writes.isEmpty())
    }

    private fun callback(id: Int) = ime.javaClass.getDeclaredMethod("gatedListener", Int::class.javaPrimitiveType)
        .apply { isAccessible = true }.invoke(ime, id) as android.speech.RecognitionListener

    private fun words(value: String) = android.os.Bundle().apply {
        putStringArrayList(android.speech.SpeechRecognizer.RESULTS_RECOGNITION, arrayListOf(value))
    }

    private fun busyWhileSpeaking(block: (android.speech.RecognitionListener, android.speech.SpeechRecognizer) -> Unit) {
        DictationLanguage.set(app, DictationLanguage.ENGLISH)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            val old = ime.privateField("recognizer") as android.speech.SpeechRecognizer
            val listener = callback(turns.current)
            listener.onPartialResults(words("test words"))
            listener.onError(android.speech.SpeechRecognizer.ERROR_RECOGNIZER_BUSY)
            assertSame(old, ime.privateField("recognizer"))
            listener.onError(android.speech.SpeechRecognizer.ERROR_RECOGNIZER_BUSY)
            block(listener, old)
        }
    }

    @Test fun reviewTwiceBusyReplacesRecognizerAndRejectsOldCallbacks() {
        busyWhileSpeaking { prior, old ->
            assertNotSame("連續兩次忙碌就要重建", old, ime.privateField("recognizer"))
            assertTrue(ime.privateField("restartPending") as Boolean)
            prior.onError(android.speech.SpeechRecognizer.ERROR_RECOGNIZER_BUSY)
            prior.onPartialResults(words("wrong"))
            assertEquals("", ime.privateField("lastPartial"))
            assertTrue(turns.cancellable)
            keys.onVoiceCancel()
        }
        unchanged("")
    }

    @Test fun reviewBusyAfterReconnectStopsWithoutLosingWords() {
        busyWhileSpeaking { _, _ ->
            callback(turns.current).onError(android.speech.SpeechRecognizer.ERROR_RECOGNIZER_BUSY)
            assertFalse("重接後仍忙碌，不能無限重試", turns.cancellable)
            assertTrue(field.text.toString().contains("test words", true))
            assertTrue(hintText, listOf("沒有回應", "没有响应", "not responding").any { it in hintText })
        }
        assertTrue(net.writes.isEmpty())
    }

    @Test fun reviewSecondTapBeforeSystemResultKeepsFirstPartial() {
        DictationLanguage.set(app, DictationLanguage.ENGLISH)
        ui {
            select("", 0)
            start(VoiceMode.DICTATE)
            val id = turns.current
            requireNotNull(turns.snapshot(id)).audioAnnounced = true
            val prior = callback(id)
            prior.onPartialResults(words("first sentence"))
            keys.onOrbTap()
            assertFalse(ime.privateField("listening") as Boolean)
            keys.onOrbTap()
            assertTrue("第二段要能開始", turns.current > id && turns.cancellable)
            prior.onResults(words("changed earlier sentence"))
            ime.javaClass.getDeclaredMethod("finishSession", String::class.java)
                .apply { isAccessible = true }.invoke(ime, "second sentence")
            val result = field.text.toString().lowercase()
            assertTrue(result, "first sentence" in result && result.indexOf("first sentence") < result.indexOf("second sentence"))
            assertFalse("作廢的回呼不可誤貼", "changed" in result)
        }
        drain()
        assertTrue(net.writes.isEmpty())
    }

    @Test fun reviewStatusIconsAndSideCutoutsNeverCoverEditor() {
        if (android.os.Build.VERSION.SDK_INT >= 30) ui {
            val root = activity.findViewById<ViewGroup>(android.R.id.content).getChildAt(0)
            val saved = root.rootWindowInsets
            try {
                for ((left, right) in listOf(128 to 0, 0 to 128, 0 to 0)) {
                    val insets = android.view.WindowInsets.Builder()
                        .setInsets(android.view.WindowInsets.Type.displayCutout(), android.graphics.Insets.of(left, 0, right, 0))
                        .setInsets(android.view.WindowInsets.Type.systemBars(), android.graphics.Insets.of(0, 52, 0, 80))
                        .setInsets(android.view.WindowInsets.Type.ime(), android.graphics.Insets.of(0, 0, 0, 640))
                        .build()
                    assertEquals(left, insets.getInsets(android.view.WindowInsets.Type.displayCutout()).left)
                    root.dispatchApplyWindowInsets(insets)
                    assertEquals("試打頁避開開孔、狀態列和鍵盤", listOf(left, 52, right, 640),
                        listOf(root.paddingLeft, root.paddingTop, root.paddingRight, root.paddingBottom))
                }
            } finally { if (saved != null) root.dispatchApplyWindowInsets(saved) }
        }
    }

    @Test fun reviewStatusIconsFollowLightTheme() {
        if (android.os.Build.VERSION.SDK_INT >= 30) ui {
            val dark = (activity.resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
                android.content.res.Configuration.UI_MODE_NIGHT_YES
            val flags = requireNotNull(activity.window.insetsController).systemBarsAppearance
            assertEquals("時間和電量要看得清楚", !dark,
                flags and android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS != 0)
        }
    }

    @Test fun reviewDetachedSessionKeepsCompletedAndUnfinishedSegmentsOnce() {
        HistoryStore.restore(app, emptyList())
        ui {
            select("範例", 2)
            start(VoiceMode.DICTATE)
            val listener = callback(turns.current)
            listener.onResults(words("first sentence"))
            listener.onPartialResults(words("second draft"))
            ime.onFinishInputView(false)
            ime.onWindowHidden()
            ime.onFinishInput()
            listener.onResults(words("late and unrelated"))
            assertFalse(turns.cancellable)
        }
        unchanged("範例")
        val kept = HistoryStore.load(app).single().raw
        assertTrue(kept, kept.contains("first sentence") && kept.contains("second draft"))
        assertFalse(kept.contains("late"))
    }

    @Test fun reviewRebuildingVoiceViewRetainsTheWholeTranscript() {
        ui {
            select("範例", 2)
            start(VoiceMode.DICTATE)
            val id = turns.current
            val listener = callback(id)
            listener.onResults(words("first sentence"))
            listener.onPartialResults(words("second draft"))
            val config = android.content.res.Configuration(ime.resources.configuration)
            config.screenWidthDp = if (config.screenWidthDp < 600) 780 else 381
            ime.onConfigurationChanged(config)
            assertTrue(turns.cancellable && turns.accepts(id))
            val text = (view.privateField("transcript") as android.widget.TextView).text.toString()
            assertTrue(text, text.contains("first sentence") && text.contains("second draft"))
            keys.onVoiceCancel()
        }
        unchanged("範例")
        assertEquals("使用者按了取消，不能寫進歷史", saved, HistoryStore.load(app))
    }

    @Test fun reviewRebuiltKeyboardKeepsChosenLayoutForSameInput() {
        ui {
            select("範例", 2)
            for (surface in listOf(KeyboardView.Surface.EN, KeyboardView.Surface.HANT, KeyboardView.Surface.HANS)) {
                keys.onSurfaceChanged(surface)
                assertEquals(surface, view.privateField("surface"))
                val config = android.content.res.Configuration(ime.resources.configuration)
                config.screenWidthDp = if (surface == KeyboardView.Surface.HANT) 340 else 780
                ime.onConfigurationChanged(config)
                assertEquals("同欄重建應保留鍵盤", surface, view.privateField("surface"))
                assertEquals("範例", field.text.toString())
            }
        }
        unchanged("範例")
    }

    @Test fun reviewMovedCursorKeepsTheInstructionOffTheWireAndInAPreview() {
        ui {
            select("保留這一段", 2)
            start(VoiceMode.HELP_WRITE)
            field.setSelection(3)
            recognized()
            assertFalse(turns.cancellable)
            assertTrue("不能把講過的指示丟掉", view.isAnswerCardVisible())
            assertEquals(utterance, view.privateField("answerContent"))
            assertEquals(3, field.selectionStart)
        }
        unchanged("保留這一段")
        assertEquals("未插入不記成成功", saved, HistoryStore.load(app))
    }

    /** 手指滑出按鍵時，Host 吞掉剛才的輸入也不能刪到長得一樣的原文。 */
    @Test fun reviewIgnoredLetterCannotBeUndoneByDeletingExistingText() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("DemoQ", 5)
            ignoreCommit = true
            keys.onInsert("Q")
            keys.onUndoInsert("Q")
            assertEquals("DemoQ", field.text.toString())
            assertEquals(5, field.selectionStart)
        }
    }

    @Test fun reviewIgnoredSpaceDoesNotConsumeExistingSpace() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo ", 5)
            ignoreCommit = true
            keys.onSpace()
            keys.onUndoSpace()
            assertEquals("Demo ", field.text.toString())
            assertEquals(5, field.selectionStart)
        }
    }

    @Test fun reviewSlidingOffCannotDeleteATwinAtAnotherPosition() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Q-Demo", 6)
            keys.onInsert("Q")
            assertEquals("Q-DemoQ", field.text.toString())
            field.setSelection(1)
            keys.onUndoInsert("Q")
            assertEquals("Q-DemoQ", field.text.toString())
            assertEquals(1, field.selectionStart)
        }
    }

    @Test fun reviewSlidingOffRestoresSelectedTextThenExpires() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("QA示範", 1, 4)
            keys.onInsert("Q")
            assertEquals("QQ", field.text.toString())
            keys.onUndoInsert("Q")
            assertEquals("QA示範", field.text.toString())
            assertEquals(1, field.selectionStart)
            assertEquals(4, field.selectionEnd)
            field.setSelection(1)
            keys.onUndoInsert("Q")
            assertEquals("QA示範", field.text.toString())
            field.setSelection(4)
            keys.onInsert("Q")
            keys.onUndoInsert("Q")
            assertEquals("QA示範", field.text.toString())
            assertEquals(4, field.selectionStart)
        }
    }

    @Test fun reviewIgnoredBackspaceCannotDuplicateTheLastLetter() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo", 4)
            ignoreKey = true
            keys.onDelete()
            assertEquals("Demo", field.text.toString())
            keys.onUndoDelete()
            assertEquals("Demo", field.text.toString())
            assertEquals(4, field.selectionStart)
        }
    }

    @Test fun reviewBackspaceDoesNotRepeatAfterHostDeletedDespiteFailure() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo👍", 6)
            simulateBackspace = true
            afterRangeDelete = { assertEquals("Demo", field.text.toString()) }
            keys.onDelete()
            assertEquals("只按了一次退格，不可連前面的字也刪掉", "Demo", field.text.toString())
            assertEquals(0, backspaces)
            keys.onUndoDelete()
            assertEquals("Demo👍", field.text.toString())
        }
    }

    @Test fun reviewBackspaceOldEmojiLengthCannotEraseTwoPlainLetters() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo", 4)
            stalePrefix = "👍"
            simulateBackspace = true
            keys.onDelete()
            assertEquals("Dem", field.text.toString())
            assertEquals(1, backspaces)
        }
    }

    /** 有些宿主從同一份快取回答游標附近的兩種查詢，完整文件已經不同。 */
    private fun oldKeyWindow(text: String, start: Int, end: Int = start) {
        val previous = EditText(activity).apply { setText(text); setSelection(start, end) }
        previousLocalText = requireNotNull(previous.onCreateInputConnection(EditorInfo()))
        stalePrefix = text.substring(0, start)
    }

    @Test fun reviewBackspaceTwoStaleAnswersCannotEraseBothLetters() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("DemoXY", 6)
            oldKeyWindow("Demo👍", 6)
            simulateBackspace = true
            keys.onDelete()
            assertEquals("一次退格不能依舊快取的長度刪兩個新字", "DemoX", field.text.toString())
            assertEquals(1, backspaces)
        }
    }

    @Test fun reviewBackspaceTwoStaleAnswersCannotRestoreAnotherWord() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("DemoY", 5)
            oldKeyWindow("DemoX", 5)
            simulateBackspace = true
            keys.onDelete()
            assertEquals("Demo", field.text.toString())
            keys.onUndoDelete()
            assertEquals("滑開只能補回實際刪掉的字", "DemoY", field.text.toString())
        }
    }

    @Test fun reviewSlidingOffDoesNotRestoreAnOldSelectionWithIdenticalBounds() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("DemoGo", 4, 6)
            oldKeyWindow("DemoDo", 4, 6)
            keys.onInsert("Q")
            assertEquals("DemoQ", field.text.toString())
            keys.onUndoInsert("Q")
            assertEquals("滑開只能補回這次被取代的原文", "DemoGo", field.text.toString())
            assertEquals(4, field.selectionStart)
            assertEquals(6, field.selectionEnd)
        }
    }

    @Test fun reviewBackspaceHiddenSelectionCannotEraseItsNeighbour() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo👍ok", 6, 8)
            staleSelection = ""
            simulateBackspace = true
            keys.onDelete()
            assertEquals("Demo👍", field.text.toString())
            assertEquals(1, backspaces)
            keys.onUndoDelete()
            assertEquals("Demo👍ok", field.text.toString())
            assertEquals(6, field.selectionStart)
            assertEquals(8, field.selectionEnd)
        }
    }

    @Test fun reviewBackspaceCannotRetryInAnotherEditor() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo👍", 6)
            val other = EditText(activity).apply { setText("Safe"); setSelection(4) }
            val next = object : InputConnectionWrapper(requireNotNull(other.onCreateInputConnection(EditorInfo())), false) {
                override fun sendKeyEvent(event: android.view.KeyEvent): Boolean {
                    if (event.keyCode == android.view.KeyEvent.KEYCODE_DEL && event.action == android.view.KeyEvent.ACTION_DOWN)
                        other.text.delete(other.length() - 1, other.length())
                    return true
                }
            }
            refuseRange = true
            afterRangeDelete = {
                ime.onCreateInputMethodInterface().startInput(next, info)
                assertSame(next, ime.currentInputConnection)
            }
            keys.onDelete()
            assertEquals("Demo👍", field.text.toString())
            assertSame(next, ime.currentInputConnection)
            assertEquals("Safe", other.text.toString())
        }
    }

    @Test fun reviewBackspaceStillWorksIfHostOnlyAcceptsAKeyEvent() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo👍", 6)
            refuseRange = true
            simulateBackspace = true
            keys.onDelete()
            assertEquals("Demo", field.text.toString())
            assertEquals(1, backspaces)
        }
    }

    @Test fun reviewSlidingOffBackspaceCannotInsertAtAnotherPosition() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo👍", 6)
            keys.onDelete()
            assertEquals("Demo", field.text.toString())
            field.setSelection(1)
            keys.onUndoDelete()
            assertEquals("Demo", field.text.toString())
            assertEquals(1, field.selectionStart)
        }
    }

    @Test fun reviewSlidingOffBackspaceRestoresOnlyOnce() {
        ui {
            keys.onSurfaceChanged(KeyboardView.Surface.EN)
            select("Demo👍", 6)
            keys.onDelete()
            assertEquals("Demo", field.text.toString())
            keys.onUndoDelete()
            keys.onUndoDelete()
            assertEquals("Demo👍", field.text.toString())
            assertEquals(6, field.selectionStart)
        }
    }

    @Test fun reviewLateWritingUpdatesOnlyTheOneDetachedRecord() = lateWriting()

    @Test fun reviewLateWritingMustNotRestoreADeletedEntry() = lateWriting { at ->
        assertTrue(HistoryStore.remove(app, at))
    }

    @Test fun reviewLateWritingMustNotRestoreHistoryAfterOptOut() = lateWriting {
        assertTrue(HistoryRetentionSetting.set(app, HistoryRetention.NONE))
        assertTrue(HistoryRetentionSetting.set(app, HistoryRetention.FOREVER))
    }

    @Test fun reviewLateWritingRespectsTheSettingsScreenRetentionPath() = lateWriting {
        assertEquals(1, HistoryStore.applyRetention(app, HistoryRetention.NONE))
        assertTrue(HistoryStore.load(app).isEmpty())
        assertEquals(0, HistoryStore.applyRetention(app, HistoryRetention.FOREVER))
    }

    @Test fun reviewLeavingDuringWriteNeverTriggersASecondSend() = lateWriting(sentAtResponse = false)

    private fun lateWriting(sentAtResponse: Boolean = true, drop: ((Long) -> Unit)? = null) {
        HistoryStore.restore(app, emptyList())
        val sent = CountDownLatch(1)
        val made = "Next week, please confirm the meeting time."
        // 區別「要求還在串流中」與「已交給伺服器，在等回答」。前者撤回後不能觸發 responseCode。
        if (sentAtResponse) net.afterBuffering = {}
        net.response = {
            sent.countDown()
            check(release.await(12, TimeUnit.SECONDS))
            200 to made
        }
        ui {
            select("Demo", 4)
            start(VoiceMode.HELP_WRITE)
            recognized()
        }
        assertTrue("測試連線要收到請求", sent.await(6, TimeUnit.SECONDS))
        ui { ime.onFinishInputView(false); ime.onWindowHidden() }
        awaitCondition("離開時先留原話") { HistoryStore.load(app).singleOrNull()?.raw == utterance }
        val entry = HistoryStore.load(app).single()
        drop?.invoke(entry.time)
        release.countDown()
        awaitCondition("回覆必須已處理") {
            var done = false
            ui { done = (ime.privateField("answersInProgress") as Map<*, *>).isEmpty() }
            done
        }
        unchanged("Demo", 1)
        if (drop == null) {
            val after = HistoryStore.load(app).single()
            assertEquals(entry.time, after.time)
            assertEquals(utterance, after.raw)
            if (sentAtResponse) assertEquals("結果回來後只補同一筆，不重複存", made, after.cleaned)
            else assertEquals("送出尚未確認時只能留原話", utterance, after.cleaned)
        } else {
            assertTrue("不可重建已刪紀錄", HistoryStore.load(app).isEmpty())
        }
    }
}
