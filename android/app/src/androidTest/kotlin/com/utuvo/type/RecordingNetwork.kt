package com.utuvo.type

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertTrue
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

/** 只替換最後一層連線。實際寫入的資料才算一筆，沒有讀取或記錄授權標頭。 */
internal class RecordingNetwork {
    class Write(val host: String, val body: String, val audio: Boolean)
    val writes = CopyOnWriteArrayList<Write>()
    @Volatile var beforeWrite: () -> Unit = {}
    /** 指定時先暫存整份要求，讀取responseCode時才真的交給接收端。 */
    @Volatile var afterBuffering: (() -> Unit)? = null
    @Volatile var response: (Write) -> Pair<Int, String> = { 200 to "這是一段測試文字" }

    fun connect(url: URL): HttpURLConnection = object : HttpURLConnection(url) {
        private var status = 200
        private var reply = ByteArray(0)
        override fun usingProxy() = false
        override fun connect() = Unit
        override fun disconnect() = Unit
        private var pending: Write? = null
        override fun getResponseCode(): Int {
            pending?.let { pending = null; deliver(it) }
            return status
        }

        private fun deliver(request: Write) {
            writes.add(request)
            val (code, content) = response(request)
            status = code
            val json = if (request.audio && !url.path.contains("/chat/")) JSONObject().put("text", content)
                else JSONObject().put("choices", JSONArray().put(
                    JSONObject().put("message", JSONObject().put("content", content))))
            reply = json.toString().toByteArray()
        }

        override fun getErrorStream() = ByteArrayInputStream(reply)
        override fun getInputStream() = ByteArrayInputStream(reply)
        override fun getOutputStream(): ByteArrayOutputStream {
            beforeWrite()
            return object : ByteArrayOutputStream() {
                override fun close() {
                    super.close()
                    if (size() == 0) return
                    val binary = url.path.contains("/audio/") || url.path.contains("generateContent")
                    val body = if (binary) "" else toString("UTF-8")
                    // 百鍊用 chat 端點，文字內容中的範例 JSON 不能誤認成錄音。
                    val audio = binary || runCatching {
                        val messages = JSONObject(body).getJSONArray("messages")
                        (0 until messages.length()).any { i ->
                            val parts = messages.getJSONObject(i).optJSONArray("content") ?: return@any false
                            (0 until parts.length()).any { j -> parts.optJSONObject(j)?.optString("type") == "input_audio" }
                        }
                    }.getOrDefault(false)
                    val request = Write(url.host, if (audio) "" else body, audio)
                    reset()
                    val buffered = afterBuffering
                    if (buffered == null) deliver(request) else {
                        pending = request
                        buffered()
                    }
                }
            }
        }
    }
}

internal fun awaitCondition(message: String, timeoutMs: Long = 5000, check: () -> Boolean) {
    val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
    while (System.nanoTime() < until) {
        if (check()) return
        Thread.sleep(25)
    }
    assertTrue(message, check())
}

internal fun Any.privateField(name: String): Any? =
    javaClass.getDeclaredField(name).apply { isAccessible = true }.get(this)
