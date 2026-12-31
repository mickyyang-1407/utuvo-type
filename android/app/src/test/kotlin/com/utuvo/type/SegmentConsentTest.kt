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

class SegmentConsentTest {
    @Test fun revokingConsentDuringSegmentConnectLeavesTheOutputStreamEmpty() {
        val allowed = AtomicBoolean(true)
        val received = ByteArrayOutputStream()
        val local = object : HttpURLConnection(URL("https://example.invalid/")) {
            override fun connect() {}
            override fun disconnect() {}
            override fun usingProxy() = false
            override fun getOutputStream(): ByteArrayOutputStream {
                allowed.set(false)
                return received
            }
            override fun getResponseCode() = 200
            override fun getInputStream() = ByteArrayInputStream("""{"text":"測試"}""".toByteArray())
        }
        val transport = CloudASR.Transport { request, remaining ->
            CloudASR.HttpTransport.send(request, remaining, local)
        }
        ChunkedASR.transcribeSegment(FloatArray(16_000) { 0.125f }, "zh-TW", emptyList(),
            Provider.GROQ, "fixture", null, transport, allowed = { allowed.get() })
        assertFalse("必須真的嘗試取得這一段的傳輸串流", allowed.get())
        assertTrue("連線中撤回授權，仍送出分段音訊", received.size() == 0)
    }
}
