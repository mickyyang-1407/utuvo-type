package com.utuvo.type.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse

/** 外層是 JSON，不能讓內層的空回覆取代原文或藏住原來的問題。 */
class AskPayloadTest {
    private fun fromSelection(raw: String) = VoiceModes.parseAskReply(raw, hasSelection = true)

    private fun expectEmpty(raw: String) {
        val parsed = fromSelection(raw)
        assertFalse(parsed.isReplace)
        assertEquals("", parsed.text)
    }

    @Test fun emptyReplaceFence() =
        expectEmpty("""{"action":"replace","text":"```\n```"}""")

    @Test fun emptyAnswerFence() =
        expectEmpty("""{"action":"answer","text":"好的：\n```text\n   \n```"}""")

    @Test fun emptyReplacementIsNotTheJson() =
        expectEmpty("""{"action":"replace","text":"  "}""")

    @Test fun invisibleReplacementNeverErases() =
        expectEmpty("{\"action\":\"replace\",\"text\":\"\u200b\u2060\ufeff\"}")

    @Test fun duplicateActionIsNotACommand() {
        assertFalse(fromSelection("""{"action":"answer","action":"replace","text":"另一段"}""").isReplace)
    }

    @Test fun duplicateTextIsNotACommand() {
        assertFalse(fromSelection("""{"action":"replace","text":"原文","text":"另一段"}""").isReplace)
    }

    @Test fun unescapedNewlineIsNotACommand() {
        assertFalse(fromSelection("{\"action\":\"replace\",\"text\":\"這裡\n換行\"}").isReplace)
    }

    @Test fun unexpectedFieldIsNotACommand() {
        assertFalse(fromSelection("""{"action":"replace","text":"另一段","error":"回答失敗"}""").isReplace)
    }

    @Test fun keepMeaningfulCodeAndEscapedNewlines() {
        val original = "```kt\nprintln(1)\n```"
        assertEquals(VoiceModes.AskReply(VoiceModes.AskReply.REPLACE, original),
            fromSelection("""{"action":"replace","text":"```kt\nprintln(1)\n```"}"""))
    }
}
