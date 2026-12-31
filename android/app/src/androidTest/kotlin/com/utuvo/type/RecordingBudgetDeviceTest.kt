package com.utuvo.type

import androidx.test.ext.junit.runners.AndroidJUnit4
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** 使用實際編碼器與程式本來的總時限。只把合成資料交給測試替身。 */
@RunWith(AndroidJUnit4::class)
class RecordingBudgetDeviceTest {
    @Test fun settingsTimeoutCanDeliverThirtySeconds() = checkDelivery(30)

    @Test fun longDictationHasTimeToReachTransport() = checkDelivery(90)

    private fun checkDelivery(seconds: Int) {
        val audio = FloatArray(16_000 * seconds) { if (it % 40 < 20) 0.125f else -0.125f }
        val sent = AtomicInteger()
        val remaining = AtomicLong()
        val result = CloudASR.transcribe(audio, "zh-TW", emptyList(), SmartCleanup.Provider.GROQ, "fixture",
            transport = CloudASR.Transport { request, ms ->
                assertEquals("api.groq.com", java.net.URI(request.url).host)
                assertTrue(request.body.size > 1024)
                remaining.set(ms)
                sent.incrementAndGet()
                CloudASR.Response(200, """{"text":"測試完成"}""".toByteArray())
            })
        assertEquals("編碼耗完整次辨識時限", 1, sent.get())
        assertTrue("送出時已經沒有等待時間", remaining.get() > 1)
        assertEquals("測試完成", result)
    }
}
