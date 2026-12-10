package com.utuvo.type.core

import kotlin.test.Test
import kotlin.test.assertEquals

/** 同 Swift CorrectionInterjectionTests 與 SentenceMood 修正。 */
class CorrectionInterjectionTest {
    private fun cleaned(raw: String): String = Normalizer().normalize(raw).cleaned

    @Test
    fun interjectionAfterCorrectionMarkerStillCorrects() {
        assertEquals("取樣率用96K", cleaned("取樣率用48K，不是喔，是96K"))
        assertEquals("取樣率用96K", cleaned("取樣率用48K，不對喔，是96K"))
        assertEquals("取樣率用96K", cleaned("取樣率用48K，不是啦，是96K"))
        assertEquals("取樣率用96K", cleaned("取樣率用48K，不對呀，是96K"))
    }

    @Test
    fun interjectionWithoutFollowingCommaIsLeftAlone() {
        assertEquals("這樣不是喔。", cleaned("這樣不是喔。"))
        assertEquals("你確定不是喔？", cleaned("你確定不是喔？"))
        assertEquals("這樣不是啦。", cleaned("這樣不是啦。"))
    }

    @Test
    fun monthDaySelfCorrectionDoesNotDuplicateMonth() {
        assertEquals("約在10月15號", cleaned("約在10月5號，不對，10月15號"))
        assertEquals("約在6月3號", cleaned("約在5月3號，不對，6月3號"))
        assertEquals("約在10月15號", cleaned("約在10月5號，不對，15號"))
        assertEquals("2026 年 10 月 15 日", cleaned("2026年10月5日，不對，10月15日"))
        assertEquals("約在10 月 15 號", cleaned("約在十月五號，不對，十月十五號"))
    }

    @Test
    fun finishKeepsTheOnlyPeriodInASentence() {
        assertEquals("取樣率用九十六K。", SentenceMood.finish("取樣率用九十六K。"))
        assertEquals("我這邊沒有收到你的檔案。", SentenceMood.finish("我這邊沒有收到你的檔案。"))
        assertEquals("我們約4:00開會，地點在三樓", SentenceMood.finish("我們約4:00開會，地點在三樓。"))
        assertEquals("好", SentenceMood.finish("好。"))
    }

    @Test
    fun continuationSkipsPeriodAfterNewline() {
        assertEquals("", SentenceMood.continuationPrefix("我到了\n", "我到了"))
    }
}
