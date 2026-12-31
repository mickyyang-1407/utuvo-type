package com.utuvo.type

import android.Manifest
import android.widget.Button
import android.widget.EditText
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** 旋轉或收折重建畫面，只在記憶體接回試打內容。 */
@RunWith(AndroidJUnit4::class)
class DraftRetentionDeviceTest {
    @Test fun recreatingTheScreenKeepsPracticeTextAndSelection() {
        val draft = "尚未送出的口述"
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity {
                val field = it.viewByDescription("tryField") as EditText
                field.setText(draft)
                field.setSelection(2, 5)
            }
            scenario.recreate()
            scenario.onActivity {
                val field = it.viewByDescription("tryField") as EditText
                assertEquals("摺疊或旋轉後不應遺失口述內容", draft, field.text.toString())
                assertEquals(2, field.selectionStart)
                assertEquals(5, field.selectionEnd)
            }
        }
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity {
                assertTrue("正常離開後下一次開啟應是空的", (it.viewByDescription("tryField") as EditText).text.isEmpty())
            }
        }
    }

    @Test fun settingsReturnWithoutTheRecordingOrUnsavedKey() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val app = inst.targetContext
        val prefs = listOf("smart", "secret").map { PrefsSnapshot(app, it) }
        try {
            inst.uiAutomation.grantRuntimePermission(app.packageName, Manifest.permission.RECORD_AUDIO)
            val provider = SmartCleanup.Provider.GROQ
            SecretStore.save(app, "fixture-g", provider.secretField)
            SmartCleanup.setProvider(app, provider)
            CloudASR.setEnabled(app, true)
            ActivityScenario.launch(MainActivity::class.java).use { scenario ->
                scenario.onActivity {
                    it.viewByDescription("tab:2").performClick()
                    (it.viewByDescription("cloudKeyField") as EditText).setText("fixture-pending")
                    val test = it.viewByDescription("smartCloudAsrTest") as Button
                    assertTrue(test.isEnabled)
                    test.performClick()
                    assertEquals(it.getString(R.string.smart_cloud_asr_recording), test.text.toString())
                }
                scenario.recreate()
                scenario.onActivity {
                    assertTrue("還在設定頁", it.viewByDescription("tab:2").isSelected)
                    assertTrue((it.viewByDescription("cloudKeyField") as EditText).text.isEmpty())
                    val test = it.viewByDescription("smartCloudAsrTest") as Button
                    assertEquals(it.getString(R.string.smart_cloud_asr_test), test.text.toString())
                }
            }
        } finally {
            prefs.forEach { it.restore() }
        }
    }
}
