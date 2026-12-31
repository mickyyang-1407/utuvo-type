package com.utuvo.type

import android.Manifest
import android.content.Context
import android.content.Intent
import android.speech.SpeechRecognizer
import android.view.View
import android.view.ViewGroup
import android.view.inspector.WindowInspector
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.utuvo.type.SmartCleanup.Provider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 真的鍵盤服務、真的開始雲端錄音，讀當下畫面上那一句：錄音會送去的地方要寫、不會送的不准寫。
 * 金鑰是假的；讀完那一句就丟掉錄音，什麼都不送。輸入法要先從電腦端啟用（android/scripts/run-device-tests.sh）。
 */
@RunWith(AndroidJUnit4::class)
class RecordingHintDeviceTest {
    private val inst get() = InstrumentationRegistry.getInstrumentation()
    private val app: Context get() = inst.targetContext
    private val settings by lazy { PrefsSnapshot(app, "smart") }
    private val keys by lazy { PrefsSnapshot(app, "secret") }
    private lateinit var language: DictationLanguage
    private lateinit var service: UTUVOImeService

    @Before fun openTheKeyboard() {
        settings; keys
        language = DictationLanguage.current(app)
        for (p in Provider.entries) SecretStore.delete(app, p.secretField)
        DictationLanguage.set(app, DictationLanguage.TRADITIONAL_CHINESE)
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        val device = UiDevice.getInstance(inst)
        device.executeShellCommand("ime set ${app.packageName}/${UTUVOImeService::class.java.name}")
        // 開始測試時系統會先關掉 App，鍵盤的連線跟著斷；重開一次畫面才接得回來，光點輸入框沒有用。
        for (i in 1..4) {
            app.startActivity(Intent(app, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
            // 畫面剛重開時輸入框會換一個，點到舊的就下一輪再來。
            runCatching { device.wait(Until.findObject(By.desc("tryField")), 10_000)?.click() }
            device.wait(Until.hasObject(By.desc(app.getString(R.string.orb))), 10_000)
            inst.runOnMainSync {
                val owner = WindowInspector.getGlobalWindowViews().firstNotNullOfOrNull(::keyboardIn)
                    ?.let { KeyboardView::class.java.getDeclaredField("listener").apply { isAccessible = true }.get(it) }
                // 接收端是服務裡的匿名物件，外面那一層就是服務。
                (owner?.javaClass?.getDeclaredField("this\$0")?.apply { isAccessible = true }?.get(owner) as? UTUVOImeService)?.let { service = it }
            }
            if (::service.isInitialized) break
        }
        assertTrue("鍵盤沒出現", ::service.isInitialized)
    }

    @After fun putBack() { settings.restore(); keys.restore(); DictationLanguage.set(app, language) }

    private fun keyboardIn(v: View): KeyboardView? = when (v) {
        is KeyboardView -> v
        is ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { keyboardIn(v.getChildAt(it)) }
        else -> null
    }

    private fun field(name: String) = UTUVOImeService::class.java.getDeclaredField(name).apply { isAccessible = true }
    private fun call(name: String) = UTUVOImeService::class.java.getDeclaredMethod(name).apply { isAccessible = true }.invoke(service)

    private fun choose(p: Provider, backup: String, vararg withKey: Provider) {
        for (each in withKey) SecretStore.save(app, "fake-${each.id}", each.secretField)
        SmartCleanup.setProvider(app, p); SmartCleanup.setFallbackProvider(app, backup)
        CloudASR.setEnabled(app, true)
    }

    /** 跟按下花朵走同一串：先開雲端錄音，再由系統辨識器開始聽。[expectSending]＝這一次真的有在錄要送的那一份。 */
    private fun hint(onDevice: Boolean, expectSending: Boolean, mode: KeyboardMode = KeyboardMode.Dictate,
                     translate: Translation.Target? = null, micFails: Boolean = false): String {
        var text = ""
        var sending: Any? = null
        inst.runOnMainSync {
            field("listening").set(service, true); field("mode").set(service, mode); field("translateTarget").set(service, translate)
            call("startCloudRecording")
            if (micFails) call("dropCloudRecording")
            sending = field("cloudProvider").get(service)
            val recognizer = SpeechRecognizer.createSpeechRecognizer(service)
            UTUVOImeService::class.java.getDeclaredMethod("begin", SpeechRecognizer::class.java, Intent::class.java, Boolean::class.javaPrimitiveType)
                .apply { isAccessible = true }.invoke(service, recognizer, Intent(), onDevice)
            val kb = field("keyboard").get(service) as KeyboardView
            text = (KeyboardView::class.java.getDeclaredField("hint").apply { isAccessible = true }.get(kb) as TextView).text.toString()
            recognizer.cancel(); recognizer.destroy()
            field("recognizer").set(service, null)
            call("dropCloudRecording")
            field("listening").set(service, false); field("mode").set(service, KeyboardMode.Dictate); field("translateTarget").set(service, null)
        }
        if (expectSending) assertNotNull("這台開不了麥克風，測不到", sending) else assertEquals(null, sending)
        return text
    }

    private val deviceOnly get() = service.getString(R.string.hint_listening_device)
    private val bailian get() = service.getString(R.string.smart_service_dashscope)
    private fun has(text: String, vararg places: String) { for (p in places) assertTrue("沒寫會送到$p：$text", text.contains(p)) }
    private fun hasNot(text: String, vararg places: String) { for (p in places) assertFalse("寫了不會送的$p：$text", text.contains(p)) }

    @Test fun aRecordingThatGoesToTheUsersServiceIsNeverCalledOnDevice() {
        choose(Provider.GEMINI, "off", Provider.GEMINI, Provider.GROQ)
        val text = hint(onDevice = true, expectSending = true)
        has(text, "Gemini"); hasNot(text, "Groq", "Google")
        assertFalse(text, text == deviceOnly)
    }

    @Test fun bothPlacesAndTheBackupAreNamed() {
        choose(Provider.DASHSCOPE, "groq", Provider.DASHSCOPE, Provider.GROQ, Provider.OPENAI)
        val system = UTUVOImeService::class.java.getDeclaredMethod("systemSpeechName").apply { isAccessible = true }.invoke(service) as String
        val text = hint(onDevice = false, expectSending = true)
        has(text, system, bailian, "Groq"); hasNot(text, "OpenAI")
        has(hint(onDevice = true, expectSending = true), bailian, "Groq")
    }

    @Test fun editingASelectionNamesWhereTheVoiceGoesNotJustWhoRewrites() {
        // Claude 不能辨識語音，錄音會改送備援的 Gemini。
        choose(Provider.CLAUDE, "auto", Provider.CLAUDE, Provider.GEMINI)
        for (onDevice in listOf(true, false)) has(hint(onDevice, expectSending = true, mode = KeyboardMode.Edit("他說晚點回覆")), "Gemini")
    }

    @Test fun nothingIsClaimedWhenTheRecordingIsNotSent() {
        choose(Provider.GEMINI, "auto", Provider.GEMINI, Provider.GROQ)
        assertEquals(deviceOnly, hint(onDevice = true, expectSending = false, micFails = true))
        hasNot(hint(onDevice = false, expectSending = false, micFails = true), "Gemini", "Groq")
        val target = Translation.all.first()
        hasNot(hint(onDevice = true, expectSending = false, mode = KeyboardMode.Translate(target), translate = target), "Gemini", "Groq")
        DictationLanguage.set(app, DictationLanguage.ENGLISH)
        hasNot(hint(onDevice = false, expectSending = false), "Gemini", "Groq")
        DictationLanguage.set(app, DictationLanguage.TRADITIONAL_CHINESE)
        CloudASR.setEnabled(app, false)
        assertEquals(deviceOnly, hint(onDevice = true, expectSending = false))
    }
}
