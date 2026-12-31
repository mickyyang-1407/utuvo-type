package com.utuvo.type

import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * 錄音後換了服務、關掉雲端辨識或刪了金鑰時，[CloudASR.checkedTransport] 會在寫出去之前丟 NotConfigured。
 * 這是設定變了，不是網路問題：以前記成 transport，鍵盤就誤說「網路較慢」。
 */
class BlockedAudioOutcomeTest {
    private val groq = SmartCleanup.Provider.GROQ
    private fun speech(seconds: Double) = FloatArray((seconds * 16_000).toInt()) { if (it % 2 == 0) 0.3f else -0.3f }
    private fun ok(text: String) = CloudASR.Response(200, "{\"text\":\"$text\"}".toByteArray())

    @Test
    fun wholeRecordingBlockedBySettingsIsNotANetworkFailure() {
        val tap = CloudASR.OutcomeTap()
        val text = CloudASR.transcribe(speech(2.0), "zh-TW", emptyList(), groq, "fixture",
            transport = { _, _ -> throw SmartCleanup.NotConfigured() }, log = tap)
        assertNull(text)
        assertEquals("blocked", tap.last)
    }

    /** 錄音中前一段送出了，之後設定變了：最後一段與整段退路都停在關卡，原因照實記。 */
    @Test
    fun segmentsBlockedMidRecordingKeepTheRealReason() {
        for (stoppedAt in listOf(System.nanoTime(), null)) {
            val allowed = AtomicBoolean(true)
            val sent = AtomicInteger()
            val asr = LiveCloudASR(groq, "fixture", "zh-TW", emptyList(), transport = { _, _ ->
                if (!allowed.get()) throw SmartCleanup.NotConfigured()
                sent.incrementAndGet(); ok("前面那段")
            })
            asr.submit(speech(4.0))
            val deadline = System.nanoTime() + 5_000_000_000
            while (asr.completedSegments < 1 && System.nanoTime() < deadline) Thread.sleep(10)
            allowed.set(false)
            val tap = CloudASR.OutcomeTap()
            assertNull(asr.finish(speech(1.0), speech(5.0), log = tap, stoppedAtNanos = stoppedAt?.let { System.nanoTime() }))
            assertEquals(1, sent.get())
            assertEquals("blocked", tap.last)
        }
    }

    /** 真的連不上仍然是網路問題。 */
    @Test
    fun unreachableServiceIsStillANetworkFailure() {
        val tap = CloudASR.OutcomeTap()
        CloudASR.transcribe(speech(2.0), "zh-TW", emptyList(), groq, "fixture",
            transport = { _, _ -> throw IOException("unreachable") }, log = tap)
        assertEquals("transport", tap.last)
        assertEquals("SLOW_NETWORK", CloudFallback.notice(tap.last, null, "系統文字").name)
    }
}
