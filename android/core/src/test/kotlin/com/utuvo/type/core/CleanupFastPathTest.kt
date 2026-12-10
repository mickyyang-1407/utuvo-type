package com.utuvo.type.core

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** 同 Swift CleanupFastPathTests。 */
class CleanupFastPathTest {
    @Test
    fun cleanPunctuatedSentenceIsAlreadyFinal() {
        assertTrue(CleanupFastPath.alreadyFinal("潘老師你好，門禁卡我放在櫃檯，麻煩你收一下。"))
        assertFalse(CleanupFastPath.alreadyFinal("潘老師你好，門禁卡我放在櫃檯，麻煩你收一下。", hasCustomPreset = true))
    }

    @Test
    fun missingTerminalPunctuationIsNotFinal() {
        assertFalse(CleanupFastPath.alreadyFinal("潘老師你好，門禁卡我放在櫃檯"))
    }

    @Test
    fun fillerBlocksFastPath() {
        assertFalse(CleanupFastPath.alreadyFinal("呃，明天下午開會。"))
        assertFalse(CleanupFastPath.alreadyFinal("um, let us meet tomorrow."))
    }

    @Test
    fun selfCorrectionBlocksFastPath() {
        assertFalse(CleanupFastPath.alreadyFinal("明天三點，不對，三點半開會。"))
        assertFalse(CleanupFastPath.alreadyFinal("幫我轉給小明，不是，是小華。"))
        assertFalse(CleanupFastPath.alreadyFinal("約明天，不是喔，是後天。"))
    }

    @Test
    fun ordinaryNegationStillUsesFastPath() {
        assertTrue(CleanupFastPath.alreadyFinal("這不是我的東西，麻煩再確認一下。"))
    }

    @Test
    fun listCueBlocksFastPath() {
        assertFalse(CleanupFastPath.alreadyFinal("第一先訂停車，然後線上報到。"))
    }

    @Test
    fun chineseTimeNeedsFormatting() {
        assertFalse(CleanupFastPath.alreadyFinal("這週五下午三點開會。"))
    }

    @Test
    fun arabicDigitsNeedFormatting() {
        assertFalse(CleanupFastPath.alreadyFinal("金額是 12 塊。"))
    }

    @Test
    fun longSentenceIsNotFastPath() {
        val long = "這是一段很長的句子，".repeat(6) + "結束。"
        assertFalse(CleanupFastPath.alreadyFinal(long))
    }

    @Test
    fun markdownBlocksFastPath() {
        assertFalse(CleanupFastPath.alreadyFinal("- 買牛奶。"))
    }
}
