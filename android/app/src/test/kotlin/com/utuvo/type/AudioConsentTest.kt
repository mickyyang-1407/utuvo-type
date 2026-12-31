package com.utuvo.type

import com.utuvo.type.SmartCleanup.Provider
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioConsentTest {
    @Test fun revokingConsentDuringConnectLeavesTheOutputStreamEmpty() {
        for (revoke in listOf(true, false)) {
            val allowed = AtomicBoolean(true)
            val opened = AtomicBoolean()
            val received = ByteArrayOutputStream()
            val local = object : HttpURLConnection(URL("https://example.invalid/")) {
                override fun connect() {}
                override fun disconnect() {}
                override fun usingProxy() = false
                override fun getOutputStream(): ByteArrayOutputStream {
                    opened.set(true)
                    if (revoke) allowed.set(false)
                    return received
                }
                override fun getResponseCode() = 200
                override fun getInputStream() = ByteArrayInputStream("""{"text":"測試"}""".toByteArray())
            }
            val inMemory = CloudASR.Transport { request, remaining ->
                CloudASR.HttpTransport.send(request, remaining, local)
            }
            CloudASR.transcribe(FloatArray(16_000) { 0.125f }, "zh-TW", emptyList(), Provider.GROQ, "fixture",
                transport = inMemory, allowed = { allowed.get() })
            assertTrue("必須真的嘗試取得傳輸串流", opened.get())
            if (revoke) assertFalse("連線等待期間撤回授權，仍送出音訊", received.size() > 0)
            else assertTrue(received.size() > 0)
        }
    }

    @Test fun removingThePrimaryKeyRevokesQueuedAudio() {
        val keys = mutableMapOf(Provider.GROQ to "fixture")
        fun allowed() = CloudASR.permits(Provider.GROQ, "off", Provider.GROQ, keys::get)
        assertTrue(allowed())
        keys.clear()
        assertFalse("移除金鑰後仍允許送出已排隊的錄音", allowed())
    }
}
