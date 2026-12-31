package com.utuvo.type

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 只在本機接收合成請求。排隊時還有授權，寫入前已換了欄位。 */
class TextConsentTest {
    @Test fun revokingQueuedTextBeforeWriteSendsNoBody() {
        val received = AtomicInteger()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/complete") { exchange ->
            exchange.use {
                received.addAndGet(it.requestBody.readBytes().size)
                val result = """{"choices":[{"message":{"content":"完成"}}]}""".toByteArray()
                it.sendResponseHeaders(200, result.size.toLong())
                it.responseBody.use { output -> output.write(result) }
            }
        }
        server.start()
        try {
            val endpoint = "http://127.0.0.1:${server.address.port}/complete"
            val allowed = AtomicBoolean(true)
            fun send(check: () -> Boolean) = SmartCleanup.complete(endpoint, "fixture",
                SmartCleanup.Provider.GROQ, "fixture", "翻譯", "測試用文字", 3000L, allowed = check)
            val failure = runCatching { send { allowed.getAndSet(false) } }.exceptionOrNull()
            assertEquals("已撤回的文字仍傳給服務", 0, received.get())
            assertTrue(failure is CancellationException)
            assertEquals("完成", send { true })
            assertTrue(received.get() > 0)
        } finally {
            server.stop(0)
        }
    }
}
