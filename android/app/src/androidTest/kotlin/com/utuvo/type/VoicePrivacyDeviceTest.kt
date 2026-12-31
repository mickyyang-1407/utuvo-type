package com.utuvo.type

import android.Manifest
import android.content.Intent
import android.text.InputType
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.view.inspector.WindowInspector
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.utuvo.type.core.HistoryRetention
import com.utuvo.type.core.VoiceMode
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 透過系統真的接上的輸入法切換欄位，不需要麥克風輸入、語言包或外部服務。 */
@RunWith(AndroidJUnit4::class)
class VoicePrivacyDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val prefs = listOf("smart", "history", "secret").map { PrefsSnapshot(app, it) }
    private val history = HistoryStore.load(app)
    private lateinit var activity: MainActivity
    private lateinit var ime: UTUVOImeService
    private val turns get() = read("turns") as VoiceTurns
    private val editor get() = requireNotNull(ime.currentInputEditorInfo)
    private val input get() = activity.viewByDescription("tryField") as EditText

    private fun read(name: String) = UTUVOImeService::class.java.getDeclaredField(name)
        .apply { isAccessible = true }.get(ime)

    private fun call(name: String) = UTUVOImeService::class.java.getDeclaredMethod(name)
        .apply { isAccessible = true }.invoke(ime)

    private fun keyboard(view: View): KeyboardView? = when (view) {
        is KeyboardView -> view
        is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { keyboard(view.getChildAt(it)) }
        else -> null
    }

    @Before fun connect() {
        for (provider in SmartCleanup.Provider.entries) SecretStore.delete(app, provider.secretField)
        SmartCleanup.setEnabled(app, false)
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        val device = UiDevice.getInstance(inst)
        device.executeShellCommand("ime set com.utuvo.type/.UTUVOImeService")
        for (attempt in 1..3) {
            activity = inst.startActivitySync(Intent(app, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
            runCatching { device.wait(Until.findObject(By.desc("tryField")), 5000)?.click() }
            device.wait(Until.hasObject(By.desc(app.getString(R.string.orb))), 5000)
            inst.runOnMainSync {
                val kb = WindowInspector.getGlobalWindowViews().firstNotNullOfOrNull(::keyboard) ?: return@runOnMainSync
                val owner = KeyboardView::class.java.getDeclaredField("listener").apply { isAccessible = true }.get(kb)
                ime = owner.javaClass.getDeclaredField("this\$0").apply { isAccessible = true }.get(owner) as UTUVOImeService
            }
            if (::ime.isInitialized && ime.currentInputEditorInfo != null) return
        }
        error("輸入法沒有連上測試欄位")
    }

    @After fun restore() {
        inst.runOnMainSync {
            if (::ime.isInitialized) call("cancelVoiceTurn")
            if (::activity.isInitialized) activity.finish()
        }
        inst.waitForIdleSync()
        prefs.forEach { it.restore() }
        HistoryStore.restore(app, history)
    }

    @Test fun passwordsNeverStartVoiceOrCloudRecording() {
        SmartCleanup.setProvider(app, SmartCleanup.Provider.GROQ)
        SecretStore.save(app, "fixture", SmartCleanup.Provider.GROQ.secretField)
        CloudASR.setEnabled(app, true)
        val types = listOf(
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
            InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
        )
        inst.runOnMainSync {
            for (type in types) {
                editor.inputType = type
                ime.onStartInputView(editor, true)
                val previous = turns.current
                try {
                    call("startListening")
                    assertEquals("密碼欄位不該建立語音工作", previous, turns.current)
                    assertFalse(read("listening") as Boolean)
                    assertFalse((read("cloudRecorder") as CloudRecorder).hasSamplesToClaim)
                } finally {
                    call("cancelVoiceTurn")
                }
            }
        }
    }

    @Test fun verificationCodeHintBlocksHelpWriteBeforeReadingContext() {
        inst.runOnMainSync {
            editor.inputType = InputType.TYPE_CLASS_TEXT
            editor.hintText = "驗證碼"
            ime.onStartInputView(editor, true)
            val previous = turns.current
            UTUVOImeService::class.java.getDeclaredMethod("selectVoiceMode", VoiceMode::class.java)
                .apply { isAccessible = true }.invoke(ime, VoiceMode.HELP_WRITE)
            try {
                call("startListening")
                assertEquals(previous, turns.current)
                assertFalse(read("listening") as Boolean)
            } finally {
                call("cancelVoiceTurn")
            }
        }
    }

    @Test fun lateDictationCannotCommitOrWriteHistoryInPassword() {
        inst.runOnMainSync {
            val id = turns.start(TurnSnapshot(KeyboardMode.Dictate, VoiceMode.DICTATE))
            turns.stopped(id)
            editor.inputType = InputType.TYPE_CLASS_NUMBER or InputType.TYPE_NUMBER_VARIATION_PASSWORD
            UTUVOImeService::class.java.getDeclaredMethod("deliver", String::class.java, Int::class.javaPrimitiveType)
                .apply { isAccessible = true }.invoke(ime, "敏感欄位測試", id)
        }
        (read("cloudWorker") as ExecutorService).submit {}.get(5, TimeUnit.SECONDS)
        inst.waitForIdleSync()
        assertEquals("不該新增原文或整理結果", history.size, HistoryStore.load(app).size)
        inst.runOnMainSync { assertTrue(input.text.isEmpty()) }
    }

    private fun startTranslation(): Int {
        val target = Translation.all.first { it.code == "en" }
        val id = turns.start(TurnSnapshot(KeyboardMode.Translate(target), VoiceMode.DICTATE))
        turns.stopped(id)
        assertTrue(turns.isLive(id))
        return id
    }

    private fun pendingDelivery() = ime.translationDelivery("口述", "原文", Translation.all.first { it.code == "en" },
        FieldToneHint.Kind.CHAT, InputType.TYPE_CLASS_TEXT, startTranslation())

    private fun finishInAnotherField(outcome: Result<String>) {
        lateinit var finish: (Result<String>) -> Unit
        lateinit var other: EditText
        val protectedText = "新欄位原有的選取"
        inst.runOnMainSync {
            finish = pendingDelivery()
            other = EditText(activity).apply {
                id = View.generateViewId()
                inputType = InputType.TYPE_CLASS_TEXT
                setText(protectedText)
            }
            activity.addContentView(other, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 140))
            assertTrue(other.requestFocus())
            other.selectAll()
        }
        val deadline = android.os.SystemClock.elapsedRealtime() + 5_000L
        while (ime.currentInputEditorInfo?.fieldId != other.id && android.os.SystemClock.elapsedRealtime() < deadline) {
            Thread.sleep(50)
        }
        inst.runOnMainSync {
            assertEquals("確認輸入法已連到新欄位", other.id, editor.fieldId)
            assertTrue(other.hasFocus())
            assertTrue(other.hasSelection())
            finish(outcome)
        }
        inst.waitForIdleSync()
        inst.runOnMainSync {
            assertEquals("新的選取內容被舊結果蓋掉", protectedText, other.text.toString())
            assertTrue(other.hasSelection())
            assertTrue(input.text.isEmpty())
        }
        (read("cloudWorker") as ExecutorService).submit {}.get(5, TimeUnit.SECONDS)
        assertEquals(history.size, HistoryStore.load(app).size)
    }

    @Test fun lateTranslationCannotOverwriteAnotherEditorsSelection() {
        finishInAnotherField(Result.success("Translated result"))
    }

    @Test fun translationFailureCannotOverwriteAnotherEditorWithOriginal() {
        finishInAnotherField(Result.failure(IllegalStateException("fixture")))
    }

    @Test fun sameEditorReceivesItsOwnTranslation() {
        inst.runOnMainSync {
            pendingDelivery()(Result.success("Translated result"))
        }
        inst.waitForIdleSync()
        inst.runOnMainSync { assertTrue(input.text.toString().contains("Translated result")) }
        (read("cloudWorker") as ExecutorService).submit {}.get(5, TimeUnit.SECONDS)
    }

    @Test fun switchingEditorsInvalidatesEveryPendingTranslation() {
        inst.runOnMainSync {
            val first = startTranslation()
            val second = startTranslation()
            val other = EditorInfo().apply {
                inputType = InputType.TYPE_CLASS_TEXT
                packageName = app.packageName
                fieldId = editor.fieldId + 1
            }
            ime.onStartInputView(other, false)
            assertFalse("切換欄位後舊翻譯仍可送出或貼上", turns.isLive(first))
            assertFalse(turns.isLive(second))
            assertFalse(turns.cancellable)
        }
    }

    @Test fun sameFieldIdInNewInputIsStillANewEditor() {
        inst.runOnMainSync {
            val id = startTranslation()
            ime.onStartInputView(editor, false)
            assertFalse("兩個無編號的輸入框也不能共用結果", turns.isLive(id))
        }
    }

    @Test fun hidingKeyboardInvalidatesTranslationAndOriginalFallback() {
        inst.runOnMainSync {
            val id = startTranslation()
            ime.onFinishInputView(false)
            assertFalse("收起鍵盤後晚到的成功與失敗都須作廢", turns.isLive(id))
        }
    }

    @Test fun restartingSameNonSensitiveFieldKeepsWork() {
        inst.runOnMainSync {
            val id = startTranslation()
            ime.onStartInputView(editor, true)
            assertTrue(turns.isLive(id))
        }
    }

    /** 測試 APK 裡的 EditText 在另一個程序，所有讀寫與選取回呼都經過 Android。 */
    private fun remote(mode: String, check: () -> Unit) {
        val device = UiDevice.getInstance(inst)
        val component = "com.utuvo.type.test/.OtherAppActivity"
        device.executeShellCommand("am start -W -n $component --es review $mode")
        try {
            requireNotNull(device.wait(Until.findObject(By.desc("remoteInput")), 6000)).click()
            assertTrue(device.wait(Until.hasObject(By.desc(app.getString(R.string.orb))), 7000))
            inst.waitForIdleSync()
            var connected = false
            inst.runOnMainSync { connected = editor.packageName == "com.utuvo.type.test" }
            assertTrue("沒有接到跨程序輸入框", connected)
            check()
        } finally { device.pressBack(); device.pressBack() }
    }

    private fun main(block: () -> Unit) {
        var result: Result<Unit>? = null
        inst.runOnMainSync { result = runCatching(block) }
        result!!.getOrThrow()
    }

    private fun remoteBefore() = ime.currentInputConnection.getTextBeforeCursor(32, 0).toString()

    @Test fun reviewBinderFilteredTranslationNeverUndoesOriginal() = remote("limit") {
        main {
            assertEquals("OK", remoteBefore())
            pendingDelivery()(Result.success("OK"))
            call("undoVoiceEdit")
            assertEquals("OK", remoteBefore())
        }
    }

    @Test fun reviewBinderRejectedCorrectionKeepsNextKeystroke() = remote("reject") {
        main {
            assertEquals("OK", remoteBefore())
            val chain = CorrectionChain()
            val id = chain.add("OK")
            val swapped = chain.swap(FieldExit(FieldTracker()) { ime.currentInputConnection }.here(), id, "NO")
            ime.currentInputConnection.commitText("x", 1)
            assertEquals("OKx", remoteBefore())
            assertFalse(swapped)
        }
    }

    @Test fun reviewBinderSelectionCallbackDoesNotCancelNextTurn() = remote("empty") {
        val deliver = ime.javaClass.getDeclaredMethod("deliver", String::class.java, Int::class.javaPrimitiveType)
            .apply { isAccessible = true }
        var second = 0
        main {
            val first = turns.start(TurnSnapshot(KeyboardMode.Dictate, VoiceMode.DICTATE))
            turns.stopped(first)
            second = turns.start(TurnSnapshot(KeyboardMode.Dictate, VoiceMode.DICTATE))
            deliver.invoke(ime, "甲段", first)
            assertEquals("甲段", remoteBefore())
        }
        Thread.sleep(250)
        inst.waitForIdleSync()
        main {
            turns.stopped(second)
            deliver.invoke(ime, "乙段", second)
            assertEquals("甲段乙段", remoteBefore())
        }
    }
}
