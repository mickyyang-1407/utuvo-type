package com.utuvo.type

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 畫面與商店說明講的「錄音、文字送到哪裡」，要跟程式真的做的事一致（三種介面語言）。 */
class CloudDestinationTextTest {
    private val root: File by lazy {
        generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
            .first { File(it, "android/app/src/main/res/values/strings.xml").isFile }
    }
    private val locales = listOf("values", "values-en", "values-zh-rCN")

    private fun string(locale: String, name: String): String =
        Regex("""<string\s+name="${Regex.escape(name)}"\s*>(.*?)</string>""", RegexOption.DOT_MATCHES_ALL)
            .find(File(root, "android/app/src/main/res/$locale/strings.xml").readText())?.groupValues?.get(1)
            ?: error("$locale 沒有 $name")

    private val systemSpeech = mapOf("values" to "系統的語音服務", "values-en" to "system speech service", "values-zh-rCN" to "系统的语音服务")
    private val backupSwitch get() = locales.associateWith { string(it, "smart_failover_toggle") }

    /** 沒存金鑰時，系統的語音服務照樣可能連網，不能說「完全本機」。 */
    @Test
    fun emptyKeyDoesNotPromiseFullyLocal() {
        for (locale in locales) {
            val text = string(locale, "cloud_no_key")
            assertTrue("$locale：$text", text.contains(systemSpeech.getValue(locale)) && text.contains("Google"))
            for (promise in listOf("完全本機", "完全在本机", "不連任何", "不连接任何", "fully on-device", "no cloud calls"))
                assertFalse("$locale：$text", text.contains(promise))
        }
    }

    /** Claude不能辨識語音：備援關著時走系統語音服務，要用別家的金鑰得先打開備援。 */
    @Test
    fun claudeTextMatchesTheRoute() {
        for (locale in locales) {
            val claude = string(locale, "smart_privacy_claude")
            assertTrue("$locale：$claude", claude.contains(systemSpeech.getValue(locale)))
            assertTrue("$locale：$claude", claude.contains(backupSwitch.getValue(locale)))
            assertTrue(locale, string(locale, "smart_cloud_asr_explain").contains("Claude"))
            assertTrue(locale, string(locale, "smart_cloud_asr_unsupported").contains("Google"))
        }
    }

    /** 錄音中的提示放在兩行內（200dp、13sp：中文約15字一行，英文約33個字母一行）。 */
    @Test
    fun recordingHintsNameTheServiceAndFit() {
        for (locale in locales) for (kind in listOf("unsupported", "no_key")) for (where in listOf("system", "device")) {
            val text = string(locale, "hint_asr_${kind}_$where")
            assertTrue("$locale：$text", text.contains("%1\$s"))
            val width = text.replace("%1\$s", "Claude").sumOf { if (it.code > 0x2E80) 13.0 else 6.4 }
            assertTrue("$locale 太長（$width）：$text", width <= 2 * 200)
        }
    }

    /** 沒整理的提示不在錄音中出現，只有一行（200dp、13sp），三種語言都要有。 */
    @Test
    fun skippedRefineHintFitsOneLine() {
        for (locale in locales) {
            val text = string(locale, "hint_refine_skipped_no_key")
            assertTrue("$locale：$text", text.sumOf { if (it.code > 0x2E80) 13.0 else 6.4 } <= 200)
        }
    }

    /** 缺金鑰時講的是使用者選的那一家，不能寫死Groq。 */
    @Test
    fun missingKeyTextIsNotHardcodedToGroq() {
        for (locale in locales) {
            val body = File(root, "android/app/src/main/res/$locale/strings.xml").readText()
            for (line in body.lines().filter { Regex("""name="(assistant_|hint_)""").containsMatchIn(it) })
                assertFalse("$locale：$line", line.contains("Groq"))
            assertTrue(locale, string(locale, "hint_missing_provider_key").contains("%1\$s"))
        }
    }

    /** 缺金鑰、自訂服務沒填完：鍵盤上那一句要自己說得出去哪裡處理，名稱跟App畫面上的一樣。 */
    @Test
    fun missingKeyTextSaysWhereToGo() {
        val wrong = mutableListOf<String>()
        for (locale in locales) {
            val section = string(locale, "smart_title").substringBefore("（").substringBefore(" (")
            for (name in listOf("hint_missing_provider_key", "assistant_custom_incomplete", "assistant_custom_no_endpoint", "assistant_custom_no_model")) {
                val text = string(locale, name)
                for (place in listOf(string(locale, "app_name"), string(locale, "tab_settings"), section))
                    if (!text.contains(place)) wrong += "$locale $name 沒寫「$place」：$text"
            }
        }
        assertEquals("", wrong.joinToString("\n"))
    }
}
