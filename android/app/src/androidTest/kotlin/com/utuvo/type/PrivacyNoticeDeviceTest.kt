package com.utuvo.type

import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PrivacyNoticeDeviceTest {
    @Test fun settingsExplainAudioFieldLimitsAndRetentionWithoutOpeningABrowser() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val app = inst.targetContext
        val device = UiDevice.getInstance(inst)
        val activity = inst.startActivitySync(Intent(app, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
        try {
            inst.runOnMainSync {
                activity.viewByDescription("tab:2").performClick()
                activity.viewByDescription("privacyPolicy").performClick()
            }
            val notice = By.pkg(app.packageName).textContains("500")
            assertTrue(device.wait(Until.hasObject(notice), 5000))
            val details = device.findObjects(notice).map { it.text.orEmpty() }
            assertTrue("隱私說明缺少欄位限制或保存期限", details.any { it.contains("200") && it.contains("120") && it.contains("24") })
        } finally {
            inst.runOnMainSync { activity.finish() }
        }
    }
}
