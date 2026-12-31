package com.utuvo.type

import android.view.textservice.SpellCheckerSession
import android.view.textservice.TextServicesManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import java.util.Locale
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assume.assumeNotNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 系統是繁中時，英文模式仍要拿到英文拼字服務；使用者關掉系統拼字檢查就不問。
 * Android 10、11走的是另一條判斷，要在那兩版各跑一次。只用隔離模擬器，會改系統的拼字開關。
 */
@RunWith(AndroidJUnit4::class)
class EnglishSpellCheckDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val device = UiDevice.getInstance(inst)
    private var saved = ""

    private fun shell(command: String) = device.executeShellCommand(command).trim()

    @Before fun save() {
        saved = shell("settings get secure spell_checker_enabled")
        shell("settings put secure spell_checker_enabled 1")
        assertEquals("這個測試要在繁中系統跑", "zh", Locale.getDefault().language)
        // 這台有英文拼字服務才測得出來。
        val tsm = app.getSystemService(TextServicesManager::class.java)
        var direct: SpellCheckerSession? = null
        inst.runOnMainSync { direct = tsm.newSpellCheckerSession(null, Locale.US, listener, false) }
        assumeNotNull(direct)
        direct!!.close()
    }

    @After fun restore() {
        if (saved == "null" || saved.isEmpty()) shell("settings delete secure spell_checker_enabled")
        else shell("settings put secure spell_checker_enabled $saved")
    }

    private val listener = object : SpellCheckerSession.SpellCheckerSessionListener {
        override fun onGetSuggestions(results: Array<out android.view.textservice.SuggestionsInfo>?) = Unit
        override fun onGetSentenceSuggestions(results: Array<out android.view.textservice.SentenceSuggestionsInfo>?) = Unit
    }

    private fun session(): Any? {
        var out: Any? = null
        inst.runOnMainSync {
            val suggester = EnglishSuggester(app) { _, _ -> }
            out = EnglishSuggester::class.java.getDeclaredMethod("session").apply { isAccessible = true }.invoke(suggester)
            suggester.destroy()
        }
        return out
    }

    @Test fun traditionalChineseSystemStillGetsEnglishSpelling() = assertNotNull("拿不到英文拼字服務", session())

    @Test fun turningOffSystemSpellCheckIsRespected() {
        shell("settings put secure spell_checker_enabled 0")
        assertNull("使用者關掉了還在問", session())
    }
}
