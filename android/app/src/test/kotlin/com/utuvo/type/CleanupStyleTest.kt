package com.utuvo.type

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

/** 整理風格（2026-11-14，同 iOS TypelessW3Tests 的那幾條）：精簡＝新提示詞＋雲端一律寬鬆把關；忠實＝原本做法。 */
class CleanupStyleTest {
    private fun accepted(text: String, reply: String, relaxed: Boolean): Boolean = try {
        SmartCleanup.finishCleaned(reply, text, relaxed); true
    } catch (_: SmartCleanup.Rejected) { false }

    @Test
    fun conciseUsesRelaxedGateForEveryCloudProviderFaithfulKeepsOldRule() {
        for (p in SmartCleanup.Provider.entries) {
            assertTrue(SmartCleanup.relaxedFor(SmartCleanup.Style.CONCISE, p))
            assertEquals(p == SmartCleanup.Provider.CLAUDE, SmartCleanup.relaxedFor(SmartCleanup.Style.FAITHFUL, p))
        }
    }

    @Test
    fun faithfulPromptIsUnchangedAndConcisePromptHasListAndNoAnswerRules() {
        assertEquals(SmartCleanup.instructions.replace(SmartCleanup.PARAGRAPH_KEEP_RULE, SmartCleanup.PARAGRAPH_LIST_RULE),
            SmartCleanup.baseInstructions(SmartCleanup.Style.FAITHFUL, autoList = true))
        val concise = SmartCleanup.baseInstructions(SmartCleanup.Style.CONCISE, autoList = true)
        assertTrue(concise.contains(SmartCleanup.CONCISE_LIST_RULE))
        assertTrue(concise.contains("絕對不要回答"))
        assertTrue(concise.contains("徹底處理近距離與跨句改口"))
        assertTrue(concise.contains("自然微調語氣與排版"))
        assertFalse(SmartCleanup.baseInstructions(SmartCleanup.Style.CONCISE, autoList = false).contains(SmartCleanup.CONCISE_LIST_RULE))
        assertTrue(SmartCleanup.system(emptyList(), style = SmartCleanup.Style.CONCISE).startsWith(concise))
    }
}
