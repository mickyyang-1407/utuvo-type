package com.utuvo.type

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 真的偏好設定和金鑰存放：選的那家不能用時，鍵盤會拿到哪一家。金鑰是假的，不打網路。 */
@RunWith(AndroidJUnit4::class)
class RouteDeviceTest {
    private val c: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val settings = PrefsSnapshot(c, "smart")
    private val keys = PrefsSnapshot(c, "secret")

    @Before fun fakeKeys() {
        for (p in SmartCleanup.Provider.entries) SecretStore.delete(c, p.secretField)
        for (p in listOf(SmartCleanup.Provider.GEMINI, SmartCleanup.Provider.OPENAI)) SecretStore.save(c, "fake-${p.id}", p.secretField)
        CloudASR.setEnabled(c, true)
    }
    @After fun putBack() { settings.restore(); keys.restore() }

    private fun choose(p: SmartCleanup.Provider, backup: String) { SmartCleanup.setProvider(c, p); SmartCleanup.setFallbackProvider(c, backup) }

    @Test fun nothingLeavesWhenTheChosenServiceCannotAndBackupIsOff() {
        for (p in listOf(SmartCleanup.Provider.GROQ, SmartCleanup.Provider.CLAUDE, SmartCleanup.Provider.DASHSCOPE)) {
            choose(p, "off")
            assertNull(p.id, CloudASR.route(c)); assertTrue(!CloudASR.isReady(c, "zh-TW"))
            assertNull(p.id, SmartCleanup.completionRoute(c)); assertNull(p.id, Translation.cloudRoute(c))
            assertTrue(runCatching { SmartCleanup.complete(c, "s", "u") }.exceptionOrNull() is SmartCleanup.NotConfigured)
        }
    }

    @Test fun backupMovesSpeechButNeverTranslationOrRewriting() {
        choose(SmartCleanup.Provider.GROQ, "openai"); assertEquals(SmartCleanup.Provider.OPENAI, CloudASR.route(c)?.first); assertNull(SmartCleanup.completionRoute(c))
        choose(SmartCleanup.Provider.CLAUDE, "auto"); assertEquals(SmartCleanup.Provider.GEMINI, CloudASR.route(c)?.first); assertNull(SmartCleanup.completionRoute(c))
        assertTrue(CloudASR.configuredBackups(c, SmartCleanup.Provider.GEMINI).isEmpty())
        choose(SmartCleanup.Provider.GEMINI, "auto"); assertEquals(SmartCleanup.Provider.GEMINI, SmartCleanup.completionRoute(c)?.first)
        assertEquals(listOf(SmartCleanup.Provider.OPENAI), CloudASR.configuredBackups(c, SmartCleanup.Provider.GEMINI).map { it.first })
    }
}
