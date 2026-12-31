package com.utuvo.type

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.io.File

/** 設定頁兩個「測試」鈕（雲端、手機上的模型）：示範句是哪種中文，就要照那種中文整理和檢查。 */
class SettingsSampleTest {
    @Test fun onlyTheSimplifiedInterfaceIsMarkedSimplified() {
        for (tag in listOf("zh-CN", "zh-Hans-CN", "zh-Hans", "zh-SG"))
            assertEquals(tag, SmartCleanup.CleanupContext(variant = LanguageVariant.ZH_CN), sampleContext(tag))
        // 繁中、英文跟以前一樣，用預設值。
        for (tag in listOf("zh-TW", "zh-Hant-TW", "zh-HK", "en-US", "en-GB", "ja-JP"))
            assertEquals(tag, SmartCleanup.CleanupContext(), sampleContext(tag))
    }

    /** 手機上的模型跟雲端走同一段收尾（SmartCleanup.finish）：簡體不轉台灣繁體，整理好的示範句要過檢查。
     *  這裡只拿掉改口、不改同音錯字：同音字要靠手機系統的拼音，由 InterfaceLanguageDeviceTest 在模擬器上驗。 */
    @Test fun aTidiedSimplifiedSampleIsAccepted() {
        val sample = Regex("<string name=\"smart_sample\">(.*)</string>")
            .find(File("src/main/res/values-zh-rCN/strings.xml").readText())!!.groupValues[1]
        val tidy = "我们约周四下午三点在公司见，然后我到元山站以后再换车，悠悠卡记得先除值。"
        assertFalse("簡體不能轉成台灣繁體", LanguageVariant.traditionalFixerTarget(sampleContext("zh-CN").variant, "zh-TW"))
        assertEquals(tidy, SmartCleanup.finishCleaned(tidy, sample, false))
    }

    /** 兩個鈕都要把示範句的語言傳進去，漏一個就紅。 */
    @Test fun bothTestButtonsPassTheSampleLanguage() {
        val source = File("src/main/kotlin/com/utuvo/type/MainSections.kt").readText()
        // 從 SmartCleanup.xxx( 到同一句結束的「) }」，中間換行也算同一句。
        val calls = Regex("""SmartCleanup\.(\w+)\(a, a\.getString\(R\.string\.smart_sample\)(.*?)\) \}""", RegexOption.DOT_MATCHES_ALL).findAll(source).toList()
        assertEquals("雲端、手機上的模型各一個，沒有漏掉的", source.split("R.string.smart_sample)").size - 1, calls.size)
        assertEquals(listOf("run", "runOnDevice"), calls.map { it.groupValues[1] })
        val passed = "sampleContext(a.resources.configuration.locales[0].toLanguageTag())"
        assertEquals("沒有把語言傳進去的", emptyList<String>(), calls.filter { passed !in it.groupValues[2] }.map { it.groupValues[1] })
    }
}
