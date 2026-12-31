package com.utuvo.type

import android.Manifest
import android.content.Intent
import android.media.AudioManager
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.Switch
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.SmartCleanup.Provider
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SettingsDestinationDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val prefs = listOf("smart", "secret").map { PrefsSnapshot(app, it) }
    private val net = RecordingNetwork()
    private val saved = "https://saved.invalid/chat"
    private val draft = "https://draft.invalid/chat"
    private lateinit var screen: MainActivity
    private fun view(name: String) = screen.viewByDescription(name)
    private val field get() = view("smartKeyField") as EditText
    private fun ui(action: () -> Unit) {
        var result: Result<Unit>? = null
        inst.runOnMainSync { result = runCatching(action) }
        result!!.getOrThrow()
    }

    @Before fun setup() {
        testConnection = net::connect
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        Provider.entries.forEach { SecretStore.delete(app, it.secretField) }
        SmartCleanup.setCustom(app, saved, "saved-model")
        SmartCleanup.setProvider(app, Provider.GROQ)
        SmartCleanup.setEnabled(app, true)
        SmartCleanup.setFallbackProvider(app, "auto")
        CloudASR.setEnabled(app, true)
        for (p in listOf(Provider.GROQ, Provider.GEMINI, Provider.CUSTOM)) {
            SecretStore.save(app, "fixture-" + p.id, p.secretField)
        }
        screen = inst.startActivitySync(Intent(app, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
        ui { view("tab:2").performClick() }
    }

    @After fun restore() {
        if (::screen.isInitialized) ui { screen.finish() }
        inst.waitForIdleSync()
        prefs.forEach { it.restore() }
        testConnection = null
    }

    private fun View.inputs(): List<EditText> = when (this) {
        is EditText -> listOf(this)
        is ViewGroup -> (0 until childCount).flatMap { getChildAt(it).inputs() }
        else -> emptyList()
    }

    private fun customDraft(typedFirst: Boolean = false) {
        view("smartProvider:custom").performClick()
        if (typedFirst) field.setText("draft-for-saved")
        val inputs = screen.window.decorView.inputs()
        inputs.single { it.hint == app.getString(R.string.smart_custom_endpoint) }.setText(draft)
        inputs.single { it.hint == app.getString(R.string.smart_custom_model) }.setText("draft-model")
    }

    private fun waitForTest() {
        awaitCondition("測試沒有結束", 10000) {
            var done = false
            ui { done = view("smartTest").isEnabled }
            done
        }
    }

    @Test fun providerChangeCannotSaveAnotherProvidersDraft() {
        ui {
            field.setText("draft-for-groq")
            view("smartProvider:gemini").performClick()
            view("smartSave").performClick()
            assertTrue(field.text.isEmpty())
            assertTrue("另一家的輸入被存入新服務", SmartCleanup.key(app, Provider.GEMINI) == "fixture-gemini")
        }
    }

    @Test fun changingAddressRequiresNewConfirmationEvenForUnsavedInput() {
        ui { customDraft(typedFirst = true); view("smartSave").performClick() }
        assertEquals(saved, SmartCleanup.customEndpoint(app))
        assertTrue(SmartCleanup.key(app, Provider.CUSTOM) == "fixture-custom")
    }

    @Test fun testCannotUseStoredCredentialAtNewAddressOrChangeSettings() {
        ui { customDraft(); view("smartTest").performClick() }
        waitForTest()
        assertEquals(0, net.writes.size)
        assertEquals(saved, SmartCleanup.customEndpoint(app))
        assertEquals("saved-model", SmartCleanup.customModel(app))
    }

    @Test fun testingNewDraftLeavesSavedEndpointModelAndCredentialIntact() {
        ui { customDraft(); field.setText("draft-for-new"); view("smartTest").performClick() }
        waitForTest()
        assertEquals(listOf("draft.invalid"), net.writes.map { it.host })
        assertTrue(net.writes.single().body.contains("draft-model"))
        assertEquals(saved, SmartCleanup.customEndpoint(app))
        assertEquals("saved-model", SmartCleanup.customModel(app))
        assertTrue(SmartCleanup.key(app, Provider.CUSTOM) == "fixture-custom")
        ui { view("smartSave").performClick() }
        assertEquals(draft, SmartCleanup.customEndpoint(app))
        assertEquals("draft-model", SmartCleanup.customModel(app))
        assertTrue(SmartCleanup.key(app, Provider.CUSTOM) == "draft-for-new")
    }

    @Test fun rateLimitedTestCannotSucceedThroughAnotherProvider() {
        net.response = { if (it.host == "api.groq.com") 429 to "" else 200 to app.getString(R.string.smart_sample) }
        ui { view("smartTest").performClick() }
        waitForTest()
        assertEquals(listOf("api.groq.com"), net.writes.map { it.host })
        ui { assertTrue((view("smartMessage") as TextView).text.contains("429")) }
    }

    @Test fun settingChangeDuringConnectionCancelsPendingTest() {
        net.beforeWrite = { SmartCleanup.setProvider(app, Provider.GEMINI) }
        ui { view("smartTest").performClick() }
        waitForTest()
        assertEquals(0, net.writes.size)
    }

    @Test fun cancellingRealSettingsRecorderReleasesMicAndPreventsTimedUpload() {
        val audio = requireNotNull(app.getSystemService(AudioManager::class.java))
        val initial = audio.activeRecordingConfigurations.size
        ui { view("smartCloudAsrTest").performClick() }
        val owner = screen.privateField("sections")!!.privateField("cloudTest")!!
        val recorder = owner.privateField("current")!!.privateField("recorder") as CloudRecorder
        awaitCondition("錄音未取得麥克風") {
            recorder.isActive && audio.activeRecordingConfigurations.size > initial
        }
        ui {
            val toggle = view("smartCloudAsr") as Switch
            toggle.isChecked = false
            toggle.isChecked = true
        }
        awaitCondition("麥克風沒有釋放") {
            !recorder.hasSamplesToClaim && audio.activeRecordingConfigurations.size == initial
        }
        Thread.sleep(31_000)
        assertEquals("取消的測試仍有送出", 0, net.writes.size)
        ui { view("smartCloudAsrTest").performClick() }
        Thread.sleep(750)
        ui { view("smartCloudAsrTest").performClick() }
        awaitCondition("正常對照沒有送出") { net.writes.isNotEmpty() }
        assertEquals(listOf("api.groq.com"), net.writes.map { it.host })
        assertTrue(net.writes.single().audio)
    }

    @Test fun undoCannotRestorePreviousProvidersCredentialIntoCurrentDraft() {
        ui {
            field.setText("other-provider-draft")
            view("smartProvider:gemini").performClick()
            field.onTextContextMenuItem(android.R.id.undo)
            view("smartSave").performClick()
            assertTrue(SmartCleanup.key(app, Provider.GEMINI) == "fixture-gemini")
        }
    }

    @Test fun changingSavedEndpointInvalidatesCredentialUntilReconfirmed() {
        SmartCleanup.setProvider(app, Provider.CUSTOM)
        SmartCleanup.setCustom(app, draft, "draft-model")
        val done = java.util.concurrent.CountDownLatch(1)
        SmartCleanup.completeAsync(app, "sample", "sample") { done.countDown() }
        assertTrue(done.await(10, TimeUnit.SECONDS))
        assertTrue("新網址收到舊憑證的請求", net.writes.isEmpty())
        assertFalse(SecretStore.hasKey(app, Provider.CUSTOM.secretField))
        SmartCleanup.setCustom(app, saved, "saved-model")
        assertFalse(SecretStore.hasKey(app, Provider.CUSTOM.secretField))
    }

    @Test fun changingCloudConsentOutsideThisViewStopsSettingsRecording() {
        ui { view("smartCloudAsrTest").performClick() }
        val owner = screen.privateField("sections")!!.privateField("cloudTest")!!
        val recorder = owner.privateField("current")!!.privateField("recorder") as CloudRecorder
        awaitCondition("沒有開始錄音") { recorder.isActive }
        CloudASR.setEnabled(app, false)
        CloudASR.setEnabled(app, true)
        inst.waitForIdleSync()
        assertFalse(recorder.isActive)
        assertFalse(recorder.hasSamplesToClaim)
        assertNull(owner.privateField("current"))
        assertTrue(net.writes.isEmpty())
    }

    @Test fun anOlderCustomCredentialWithoutAnAddressBindingRequiresReentry() {
        // 舊版只要測試就可能變更正式網址，無法證實舊憑證是為哪個網址輸入的。
        app.getSharedPreferences("smart", 0).edit().remove("customRevision").commit()
        app.getSharedPreferences("secret", 0).edit().remove("customRevision").commit()
        ui {
            view("smartProvider:custom").performClick()
            view("smartTest").performClick()
        }
        awaitCondition("無法驗證舊版設定狀態") {
            var inactive = false
            ui { inactive = !SecretStore.hasKey(app, Provider.CUSTOM.secretField) || view("smartTest").isEnabled }
            inactive
        }
        assertEquals(0, net.writes.size)
        assertFalse(SecretStore.hasKey(app, Provider.CUSTOM.secretField))
        ui { field.setText("confirmed-again"); view("smartSave").performClick(); view("smartTest").performClick() }
        waitForTest()
        assertEquals(listOf("saved.invalid"), net.writes.map { it.host })
    }
}
