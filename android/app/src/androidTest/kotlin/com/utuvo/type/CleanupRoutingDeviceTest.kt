package com.utuvo.type

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.SmartCleanup.Provider
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 讀真正組好的HTTP內容，假服務只收合成資料。 */
@RunWith(AndroidJUnit4::class)
class CleanupRoutingDeviceTest {
    private val app = InstrumentationRegistry.getInstrumentation().targetContext
    private val saved = listOf("smart", "secret", "dictionary", "vocabularyPacks").map { PrefsSnapshot(app, it) }
    private val transcript = "請確認下週的會議時間"
    private val markers = listOf("app-fixture", "before-fixture", "after-fixture", "hint-fixture", "field-tone-fixture", "app-tone-fixture")
    private val context = SmartCleanup.CleanupContext(markers[0], markers[1], markers[2], markers[3], markers[4], markers[5])

    @Before fun configure() {
        for (p in Provider.entries) SecretStore.delete(app, p.secretField)
        SecretStore.save(app, "fixture-g", Provider.GROQ.secretField)
        SecretStore.save(app, "fixture-b", Provider.GEMINI.secretField)
        SmartCleanup.setProvider(app, Provider.GROQ)
        SmartCleanup.setIncludeAppContext(app, true)
        SmartCleanup.setFallbackProvider(app, "auto")
        SmartCleanup.setEnabled(app, true)
    }

    @After fun restore() = saved.forEach { it.restore() }

    private fun requests(onPrimary: () -> Unit = {}): List<String> {
        val destinations = mutableListOf<String>()
        val prompts = mutableListOf<String>()
        SmartCleanup.run(app, transcript, Provider.GROQ, "fixture-g", 15000, context,
            transport = { url, _, body, _, _ ->
                val messages = JSONObject(body).getJSONArray("messages")
                destinations += java.net.URL(url).host
                prompts += messages.getJSONObject(0).getString("content")
                assertTrue(messages.getJSONObject(1).getString("content").contains(transcript))
                when (prompts.size) {
                    1 -> { onPrimary(); throw CloudLlm.HttpError(429) }
                    2 -> throw CloudLlm.HttpError(400)
                    else -> transcript
                }
            })
        assertEquals(listOf("api.groq.com", "generativelanguage.googleapis.com", "generativelanguage.googleapis.com"), destinations)
        return prompts
    }

    @Test fun rateLimitAndCompatibilityRetryNeverShareFieldContext() {
        val prompts = requests()
        for (marker in markers) {
            assertTrue("主服務應有明確允許的脈絡", marker in prompts.first())
            assertFalse("備援或重試帶入了欄位脈絡", prompts.drop(1).any { marker in it })
        }
    }

    @Test fun contextOffOmitsFieldsOnEveryAttempt() {
        SmartCleanup.setIncludeAppContext(app, false)
        val prompts = requests()
        assertTrue(prompts.none { text -> markers.any { it in text } })
    }

    @Test fun turningOffContextAlsoStripsThePrimaryCompatibilityRetry() {
        SmartCleanup.setProvider(app, Provider.GEMINI)
        val requests = mutableListOf<String>()
        SmartCleanup.run(app, transcript, Provider.GEMINI, "fixture-b", 15000, context,
            transport = { _, _, body, _, _ ->
                requests += body
                if (requests.size == 1) {
                    SmartCleanup.setIncludeAppContext(app, false)
                    throw CloudLlm.HttpError(400)
                }
                transcript
            })
        assertEquals(2, requests.size)
        assertTrue(markers.all { it in requests.first() })
        assertTrue("重試前關閉脈絡仍帶出欄位", markers.none { it in requests.last() })
    }

    @Test fun disablingFailoverBeforeRetryStopsTheRequest() {
        var calls = 0
        val failure = runCatching {
            SmartCleanup.run(app, transcript, Provider.GROQ, "fixture-g", 15000, context,
                transport = { _, _, _, _, _ ->
                    calls++
                    if (calls == 1) throw CloudLlm.HttpError(429)
                    SmartCleanup.setFallbackProvider(app, "off")
                    throw CloudLlm.HttpError(400)
                })
        }.exceptionOrNull()
        assertTrue(failure != null)
        assertEquals("使用者關閉備援後不該重試", 2, calls)
    }
}
