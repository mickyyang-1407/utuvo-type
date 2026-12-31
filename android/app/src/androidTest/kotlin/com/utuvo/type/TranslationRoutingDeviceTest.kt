package com.utuvo.type

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.SmartCleanup.Provider
import java.net.URI
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 明確指定主服務，記錄實際呼叫順序。不連網、不需要翻譯模型。 */
@RunWith(AndroidJUnit4::class)
class TranslationRoutingDeviceTest {
    private val app = InstrumentationRegistry.getInstrumentation().targetContext
    private val prefs = listOf("smart", "secret").map { PrefsSnapshot(app, it) }
    private val target = Translation.all.first { it.code == "en" }

    @Before fun configure() {
        for (p in Provider.entries) SecretStore.delete(app, p.secretField)
        for (p in listOf(Provider.DASHSCOPE, Provider.GEMINI)) SecretStore.save(app, "fixture-" + p.id, p.secretField)
        SmartCleanup.setProvider(app, Provider.DASHSCOPE)
        SmartCleanup.setFallbackProvider(app, "auto")
        SmartCleanup.setEnabled(app, false)
    }

    @After fun restore() = prefs.forEach { it.restore() }

    @Test fun failedSelectedServiceUsesLocalExactlyOnceAndNeverTriesAnotherKey() {
        for ((selected, expected) in listOf(
            Provider.DASHSCOPE to listOf("dashscope.aliyuncs.com", "local"),
            Provider.GEMINI to listOf("generativelanguage.googleapis.com", "local"),
            Provider.GROQ to listOf("local")
        )) {
            SmartCleanup.setProvider(app, selected)
            val destinations = mutableListOf<String>()
            val done = CountDownLatch(1)
            var result: String? = null
            Translation.translate(app, "翻譯測試", target, transport = { url, _, _, _, _ ->
                destinations += URI(url).host
                throw CloudLlm.HttpError(429)
            }, local = { _, _, _, finish ->
                destinations += "local"
                finish(Result.success("local result"))
            }) { result = it.getOrNull(); done.countDown() }
            assertTrue(done.await(8, TimeUnit.SECONDS))
            assertEquals(expected, destinations)
            assertEquals("local result", result)
        }
    }

    @Test fun changingProviderWhileQueuedNeverRedirectsText() {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val done = CountDownLatch(2)
        val deliveries = AtomicInteger()
        val sends = AtomicInteger()
        val transport: SmartCleanup.CompletionTransport = { _, _, _, _, _ ->
            if (sends.incrementAndGet() == 1) {
                started.countDown()
                check(release.await(8, TimeUnit.SECONDS))
            }
            "result"
        }
        fun submit() = SmartCleanup.completeAsync(app, "prompt", "fixture", transport = transport) {
            if (it.isSuccess) deliveries.incrementAndGet()
            done.countDown()
        }
        try {
            submit()
            assertTrue(started.await(8, TimeUnit.SECONDS))
            submit()
            SmartCleanup.setProvider(app, Provider.GEMINI)
        } finally {
            release.countDown()
        }
        assertTrue(done.await(8, TimeUnit.SECONDS))
        assertEquals("排隊中途換服務，文字不應改送新服務", 1, sends.get())
        assertEquals(1, deliveries.get())
    }

    @Test fun leavingEditorDiscardsLateLocalTranslationAndItsFailure() {
        SmartCleanup.setProvider(app, Provider.GROQ)
        val turns = VoiceTurns()
        for (outcome in listOf(Result.success("translation"), Result.failure(IllegalStateException()))) {
            val turn = turns.start()
            var finish: ((Result<String>) -> Unit)? = null
            var deliveries = 0
            Translation.translate(app, "測試", target, allowed = { turns.isLive(turn) },
                local = { _, _, _, done -> finish = done }) { deliveries++ }
            assertTrue(finish != null)
            turns.leaveEditor()
            finish!!(outcome)
            assertEquals("晚到的譯文和失敗後的原文都不應交付", 0, deliveries)
        }
    }
}
