package com.utuvo.type

import android.Manifest
import android.content.Intent
import android.view.View
import android.widget.Button
import android.widget.Switch
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.SmartCleanup.Provider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

internal fun MainActivity.viewByDescription(id: String): View {
    val results = ArrayList<View>()
    window.decorView.findViewsWithText(results, id, View.FIND_VIEWS_WITH_CONTENT_DESCRIPTION)
    return results.single { it.contentDescription == id }
}

/** 實際點設定頁，用合成設定，不等送出才看開關。 */
@RunWith(AndroidJUnit4::class)
class SettingsRecordingDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val settings = PrefsSnapshot(app, "smart")
    private val secrets = PrefsSnapshot(app, "secret")
    private lateinit var activity: MainActivity
    private lateinit var button: Button
    private lateinit var toggle: Switch
    private lateinit var idle: String

    @Before fun openSettings() {
        inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
        for (p in Provider.entries) SecretStore.delete(app, p.secretField)
        for (p in listOf(Provider.GROQ, Provider.GEMINI)) SecretStore.save(app, "fixture-" + p.id, p.secretField)
        SmartCleanup.setProvider(app, Provider.GROQ)
        SmartCleanup.setFallbackProvider(app, "off")
        CloudASR.setEnabled(app, true)
        activity = inst.startActivitySync(Intent(app, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
        inst.runOnMainSync {
            activity.viewByDescription("tab:2").performClick()
            button = activity.viewByDescription("smartCloudAsrTest") as Button
            toggle = activity.viewByDescription("smartCloudAsr") as Switch
            idle = button.text.toString()
        }
    }

    @After fun restore() {
        if (::activity.isInitialized) inst.runOnMainSync { activity.finish() }
        inst.waitForIdleSync()
        settings.restore()
        secrets.restore()
    }

    private fun recording(action: () -> Unit) {
        inst.runOnMainSync {
            assertTrue(button.isEnabled)
            button.performClick()
            assertTrue("沒有開始錄音", button.text.toString() != idle)
            action()
            assertEquals("沒有取消這次錄音", idle, button.text.toString())
        }
    }

    @Test fun offCannotBeEnabledByTheTestButton() {
        inst.runOnMainSync {
            toggle.isChecked = false
            assertFalse("關閉後測試鍵仍可開始", button.isEnabled)
            button.performClick()
            assertFalse(CloudASR.enabled(app))
            assertEquals(idle, button.text.toString())
        }
    }

    @Test fun switchingOffCancelsTheRecording() = recording { toggle.isChecked = false }

    @Test fun changingProviderCancelsInsteadOfRedirecting() = recording {
        activity.viewByDescription("smartProvider:gemini").performClick()
        assertEquals(Provider.GEMINI, SmartCleanup.provider(app))
    }

    @Test fun leavingSettingsCancelsTheRecording() = recording {
        activity.viewByDescription("tab:0").performClick()
    }

    @Test fun existingDashScopeKeyStillNamesItsOwnerWhenAnotherServiceIsSelected() {
        inst.runOnMainSync {
            activity.viewByDescription("smartProvider:gemini").performClick()
            val field = activity.viewByDescription("cloudKeyField") as android.widget.EditText
            assertTrue(field.hint.contains("DashScope"))
            field.setText("fixture-d")
            val group = field.parent as android.view.ViewGroup
            val buttons = group.getChildAt(group.indexOfChild(field) + 1) as android.view.ViewGroup
            buttons.getChildAt(0).performClick()
            assertTrue(field.text.isEmpty())
            assertEquals(Provider.GEMINI, SmartCleanup.provider(app))
            assertTrue("取代金鑰的輸入框沒有標示所屬服務", field.hint.contains("DashScope"))
        }
    }

    @Test fun translationLabelTracksSelectionEvenWhenRefiningIsOff() {
        inst.runOnMainSync {
            (activity.viewByDescription("smartToggle") as Switch).isChecked = false
            activity.viewByDescription("smartProvider:gemini").performClick()
            val field = activity.viewByDescription("cloudKeyField") as android.widget.EditText
            field.setText("fixture-d")
            val group = field.parent as android.view.ViewGroup
            val buttons = group.getChildAt(group.indexOfChild(field) + 1) as android.view.ViewGroup
            buttons.getChildAt(0).performClick()
            val label = activity.viewByDescription("translationDestination") as android.widget.TextView
            assertTrue(label.text.contains("Gemini"))
            assertEquals(Provider.GEMINI, Translation.cloudRoute(app)?.first)
            activity.viewByDescription("smartProvider:groq").performClick()
            assertTrue(label.text.contains("Groq"))
            assertEquals(Provider.GROQ, Translation.cloudRoute(app)?.first)
            activity.viewByDescription("smartProvider:openai").performClick()
            assertEquals(null, Translation.cloudRoute(app))
            assertTrue(label.text.isNotBlank())
            assertFalse(label.text.contains("Gemini") || label.text.contains("Groq") || label.text.contains("OpenAI"))
        }
    }

    @Test fun timedOutTestChecksConsentAndNeverStopsANewerRecording() {
        val requests = java.util.concurrent.LinkedBlockingQueue<String>()
        val fake = CloudASR.Transport { request, _ ->
            requests.add(java.net.URI(request.url).host)
            CloudASR.Response(200, """{"text":"測試完成"}""".toByteArray())
        }
        lateinit var controller: CloudTestRecording
        lateinit var test: Button
        // 模擬時間已到、排入主執行緒但尚未執行的舊計時工作。
        fun timeout(): Runnable {
            val session = controller.javaClass.getDeclaredField("current").apply { isAccessible = true }.get(controller)
            return session.javaClass.getDeclaredField("timeout").apply { isAccessible = true }.get(session) as Runnable
        }
        lateinit var previous: Runnable
        try {
            inst.runOnMainSync {
                test = Button(activity)
                controller = CloudTestRecording(activity, test, android.widget.TextView(activity), fake)
                controller.refresh()
                test.performClick()
                previous = timeout()
            }
            Thread.sleep(750)
            inst.runOnMainSync {
                // 即使開關變更沒有走畫面回呼，送出前也必須再檢查。
                CloudASR.setEnabled(app, false)
                previous.run()
                assertFalse(test.isEnabled)
                CloudASR.setEnabled(app, true)
                SmartCleanup.setProvider(app, Provider.GEMINI)
                controller.refresh()
                test.performClick()
                previous.run()
                assertEquals(activity.getString(R.string.smart_cloud_asr_recording), test.text.toString())
                SmartCleanup.setProvider(app, Provider.GROQ)
                timeout().run()
                assertEquals(idle, test.text.toString())
                test.performClick()
            }
            Thread.sleep(750)
            assertTrue(requests.isEmpty())
            inst.runOnMainSync { timeout().run() }
            assertEquals("api.groq.com", requests.poll(8, java.util.concurrent.TimeUnit.SECONDS))
            assertTrue(requests.isEmpty())
        } finally {
            inst.runOnMainSync { controller.cancel() }
        }
    }

    @Test fun pausingCancelsTheRecording() = recording {
        inst.callActivityOnPause(activity)
        inst.callActivityOnResume(activity)
    }
}
