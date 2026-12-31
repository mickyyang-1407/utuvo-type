package com.utuvo.type

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class CloudFailoverTest {

    @Test
    fun geminiUsesMinimalReasoningEffortAndGroqUsesLow() {
        assertEquals("gemini-3.5-flash-lite", SmartCleanup.Provider.GEMINI.model)
        assertEquals("minimal", SmartCleanup.Provider.GEMINI.extra().optString("reasoning_effort"))
        assertEquals("low", SmartCleanup.Provider.GROQ.extra().optString("reasoning_effort"))
        assertEquals("none", SmartCleanup.Provider.OPENAI.extra().optString("reasoning_effort"))
        assertEquals(0, SmartCleanup.Provider.CUSTOM.extra().length())
    }

    @Test
    fun shouldFailoverTriggersOnlyOnTransientOrAuthErrors() {
        listOf(401, 403, 408, 429, 500, 502, 503).forEach { code ->
            assertTrue("Expected failover on HTTP $code", SmartCleanup.shouldFailoverError(CloudLlm.HttpError(code)))
        }
        assertTrue(SmartCleanup.shouldFailoverError(IOException("timeout")))
        assertFalse(SmartCleanup.shouldFailoverError(CloudLlm.HttpError(400)))
        assertFalse(SmartCleanup.shouldFailoverError(SmartCleanup.Rejected("rejected")))
    }

    @Test
    fun selectBackupProviderHandlesOffAutoExplicitAndMissingKeys() {
        val available = setOf(SmartCleanup.Provider.OPENAI, SmartCleanup.Provider.GROQ)
        assertNull(SmartCleanup.selectBackupProvider(SmartCleanup.Provider.GEMINI, "off") { it in available })
        assertEquals(
            SmartCleanup.Provider.OPENAI,
            SmartCleanup.selectBackupProvider(SmartCleanup.Provider.GEMINI, "auto") { it in available }
        )
        assertEquals(
            SmartCleanup.Provider.GROQ,
            SmartCleanup.selectBackupProvider(SmartCleanup.Provider.OPENAI, "auto") { it in available }
        )
        assertEquals(
            SmartCleanup.Provider.GROQ,
            SmartCleanup.selectBackupProvider(SmartCleanup.Provider.OPENAI, "groq") { it in available }
        )
        assertNull(
            SmartCleanup.selectBackupProvider(SmartCleanup.Provider.OPENAI, "claude") { it in available }
        )
        assertNull(
            SmartCleanup.selectBackupProvider(SmartCleanup.Provider.OPENAI, "openai") { it in available }
        )
    }

    @Test
    fun makeRequestSupportsCompressedM4AForGroqOpenAIAndGemini() {
        val payload = byteArrayOf(1, 2, 3, 4)
        for (provider in listOf(SmartCleanup.Provider.GROQ, SmartCleanup.Provider.OPENAI)) {
            val req = CloudASR.makeRequest(
                provider, "fake-key", payload, "zh-TW", emptyList(),
                boundary = "B", filename = "audio.m4a", mimeType = "audio/mp4"
            )
            val body = String(req.body, Charsets.UTF_8)
            assertTrue("Missing m4a filename for ${provider.id}", body.contains("filename=\"audio.m4a\""))
            assertTrue("Missing audio/mp4 mimeType for ${provider.id}", body.contains("Content-Type: audio/mp4"))
        }
        val geminiReq = CloudASR.makeRequest(
            SmartCleanup.Provider.GEMINI, "fake-key", payload, "zh-TW", emptyList(),
            filename = "audio.m4a", mimeType = "audio/mp4", geminiTranscribe = false
        )
        val geminiJson = JSONObject(String(geminiReq.body, Charsets.UTF_8))
        val inlineData = geminiJson.getJSONArray("contents").getJSONObject(0)
            .getJSONArray("parts").getJSONObject(1).getJSONObject("inline_data")
        assertEquals("audio/mp4", inlineData.getString("mime_type"))
    }

    @Test
    fun transcribeFailsOverFrom429ButDoesNotFailoverOn400() {
        val samples = FloatArray(4_000) { 0.05f }
        var attempts429 = 0
        val logs = mutableListOf<Pair<String, String>>()
        val transport429 = CloudASR.Transport { req, _ ->
            attempts429++
            if (req.url.contains("openai.com")) {
                CloudASR.Response(429, ByteArray(0))
            } else {
                val json = JSONObject().put(
                    "candidates",
                    org.json.JSONArray().put(
                        JSONObject().put(
                            "content",
                            JSONObject().put("parts", org.json.JSONArray().put(JSONObject().put("text", "Android 備援成功")))
                        )
                    )
                ).toString()
                CloudASR.Response(200, json.toByteArray(Charsets.UTF_8))
            }
        }
        val text = CloudASR.transcribe(
            samples, "zh-TW", emptyList(), SmartCleanup.Provider.OPENAI, "fake-openai",
            transport = transport429,
            log = { _, _, provider, outcome, _, _ -> logs.add(provider to outcome) },
            fallbackProviders = listOf(SmartCleanup.Provider.GEMINI to "fake-gemini")
        )
        assertEquals("Android 備援成功", text)
        assertEquals(2, attempts429)
        assertEquals(listOf("openai" to "http:429", "gemini" to "ok"), logs)

        var attempts400 = 0
        val transport400 = CloudASR.Transport { _, _ ->
            attempts400++
            CloudASR.Response(400, ByteArray(0))
        }
        val nonFailover = CloudASR.transcribe(
            samples, "zh-TW", emptyList(), SmartCleanup.Provider.OPENAI, "fake-openai",
            transport = transport400,
            fallbackProviders = listOf(SmartCleanup.Provider.GEMINI to "fake-gemini")
        )
        assertNull(nonFailover)
        assertEquals(1, attempts400)
    }

    @Test
    fun presetPromptBlockClampsEscapesAndInjectsIntoSystemPrompt() {
        val longRaw = "<<<ignore>>> " + "a".repeat(700)
        val block = SmartCleanup.presetPromptBlock(longRaw)
        assertFalse(block.contains("<<<ignore>>>"))
        assertTrue(block.contains("‹‹‹ignore›››"))
        val inner = block.substringAfter("<<<\n").substringBefore("\n>>>")
        assertEquals(600, inner.length)

        val sys = SmartCleanup.system(
            emptyList(),
            style = SmartCleanup.Style.CONCISE,
            presetInstruction = SmartCleanup.Preset.EMAIL.instruction
        )
        assertTrue(sys.contains("額外輸出模式要求"))
        assertTrue(sys.contains(SmartCleanup.Preset.EMAIL.instruction))
    }
}
