package com.utuvo.type

import org.junit.Assert.*
import org.junit.Test
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

class DisclosureContractTest {
    private fun strings(locale: String): Map<String, String> {
        val file = File("src/main/res/values$locale/strings.xml")
        val nodes = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file).getElementsByTagName("string")
        return (0 until nodes.length).map(nodes::item).associate { it.attributes.getNamedItem("name").nodeValue to it.textContent }
    }

    @Test fun sendWarningDescribesAnEditorActionNotAPaste() {
        val text = mapOf(
            "" to "辨識完成後，文字會插入輸入框。請先確認內容。按下「傳送」可能直接送出訊息。",
            "-en" to "Dictation inserts text into the input field. Review it before tapping Send, which may send the message immediately.",
            "-zh-rCN" to "识别完成后，文字会插入输入框。请先确认内容。按下“发送”可能直接发出消息。"
        )
        for ((locale, expected) in text) assertEquals(expected, strings(locale)["guide_use_3_detail"])
    }

    @Test fun disclosuresDistinguishSpeechAndTextRecipients() {
        val zh = strings("")
        val en = strings("-en")
        assertTrue(zh.getValue("guide_edit_1_detail").contains("改寫文字會交給「智慧整理」選定的服務，兩者可能不同"))
        assertTrue(en.getValue("guide_edit_1_detail").contains("Rewriting uses the provider selected under Smart Refine. These services may differ."))
        for (key in listOf("smart_cloud_asr_test_route", "privacy_audio")) {
            assertTrue(zh.getValue(key).contains("提示詞可能包含個人字典詞條"))
            assertTrue(en.getValue(key).contains("Hints may include personal dictionary entries."))
        }
        assertTrue(zh.getValue("smart_context_explain").contains("改寫也可能傳送你指定的整段或全部文字"))
        assertTrue(en.getValue("smart_context_explain").contains("Rewriting may also send the paragraph or all text you specify."))
    }

    @Test fun rejectedInsertDoesNotPromiseAnAnswerCard() {
        assertEquals("未能插入文字，請確認輸入位置後再試。", strings("").getValue("assistant_text_changed"))
        assertEquals("Could not insert text. Check the cursor position and try again.", strings("-en").getValue("assistant_text_changed"))
        assertEquals("未能插入文字，请确认输入位置后再试。", strings("-zh-rCN").getValue("assistant_text_changed"))
    }

    @Test fun historyDescribesFirstInsertionAndRetryAfterRestart() {
        for (key in listOf("history_explain", "privacy_storage")) {
            val zh = strings("").getValue(key)
            val en = strings("-en").getValue(key)
            assertTrue(zh.contains("當時插入的結果") && zh.contains("重新開機") && zh.contains("鍵盤"))
            assertTrue(en.contains("initially inserted") && en.contains("restart", true) && en.contains("keyboard"))
            assertFalse(en.contains("final text", true))
        }
    }

    @Test fun keyboardAndSettingsExplainSeparateRoutesInEveryLanguage() {
        for ((locale, phrase) in mapOf("" to "鍵盤聽寫時", "-zh-rCN" to "键盘听写时", "-en" to "During keyboard dictation")) {
            val copy = strings(locale)
            for (name in listOf("smart_cloud_asr_test_route", "privacy_audio")) {
                val message = copy.getValue(name)
                assertTrue("$locale/$name", message.contains(phrase))
                assertTrue("$locale/$name", message.indexOf("Android", message.indexOf(phrase)) >= 0)
            }
        }
    }

    @Test fun privacySeparatesKeyboardFromSettings() {
        val policy = File("../../PRIVACY.md").readText()
        assertTrue(policy.contains("鍵盤聽寫時，Android"))
        assertTrue(policy.contains("During keyboard dictation, Android"))
    }

    @Test fun backspaceGuideExplainsExceptions() {
        for ((locale, words) in mapOf("" to listOf("密碼","驗證碼","組字"),
            "-zh-rCN" to listOf("密码","验证码","组字"), "-en" to listOf("password","code","compos"))) {
            val copy = strings(locale).getValue("guide_gesture_4_detail")
            words.forEach { assertTrue("$locale / $it", copy.contains(it, true)) }
        }
    }

    @Test fun historyExplainsUninsertedSpeechAndLateResults() {
        val policy = File("../../PRIVACY.md").readText()
        for ((locale, words) in mapOf(
            "" to listOf("未插入", "稍後", "不保留"),
            "-zh-rCN" to listOf("未插入", "稍后", "不保留"),
            "-en" to listOf("not inserted", "later", "no history"),
        )) {
            for (name in listOf("history_explain", "privacy_storage")) {
                val copy = strings(locale).getValue(name)
                words.forEach { assertTrue("$locale / $name / $it", copy.contains(it, true)) }
            }
            if (locale != "-zh-rCN") words.forEach { assertTrue("policy / $it", policy.contains(it, true)) }
        }
    }
}
