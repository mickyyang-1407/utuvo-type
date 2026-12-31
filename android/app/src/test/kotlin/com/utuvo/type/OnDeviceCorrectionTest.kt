package com.utuvo.type

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class OnDeviceCorrectionTest {
    @Test fun alignedCorrectionKeepsTheNewDayAndTheRestOfTheSentence() {
        assertEquals("我們約星期四出發，記得通知大家",
            SmartCleanup.localCorrection("我們約星期三，不對，星期四出發，記得通知大家"))
        assertEquals("你明天寄資料，然後再確認時間",
            SmartCleanup.localCorrection("你今天，不對，明天寄資料，然後再確認時間"))
    }

    @Test fun contrastAndDescriptionDoNotReplaceRejectedText() {
        assertNull(SmartCleanup.localCorrection("我們約三點，不是四點，請準時到"))
        assertNull(SmartCleanup.localCorrection("這個想法不對勁，我晚一點再聯絡你"))
    }

    @Test fun repeatsAloneAreNotACorrection() {
        assertNull(SmartCleanup.localCorrection("我、我等等會再打來"))
        assertNull(SmartCleanup.localCorrection("請告訴我明天的天氣"))
    }
}
