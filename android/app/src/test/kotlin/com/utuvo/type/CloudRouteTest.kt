package com.utuvo.type

import com.utuvo.type.SmartCleanup.Provider
import java.io.IOException
import java.net.URI
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 錄音到底送到哪一家。用假的服務收下每一次請求、記下網址，不打真網路。
 *
 * 規則（同 iOS 0.3.19）：先送使用者選的那家；它不能用時，備援關著就哪裡都不送，指定一家就只送那家，自動才照順序找。
 */
class CloudRouteTest {
    private val speech = FloatArray(32_000) { if (it % 40 < 20) 0.2f else -0.2f }
    private val everyKey = Provider.entries.associateWith { "key-${it.id}" }
    private fun only(vararg p: Provider) = p.associateWith { "key-${it.id}" }

    /** 收下請求的假服務。`answer` 給每一家的回應碼；0＝連不上。 */
    private class FakeServices(private val answer: (String) -> Int = { 200 }) : CloudASR.Transport {
        val visited: MutableList<String> = Collections.synchronizedList(ArrayList())
        override fun send(request: CloudASR.Request, remainingMs: Long): CloudASR.Response {
            val host = URI(request.url).host
            visited += host
            val code = answer(host)
            if (code == 0) throw IOException("no route to host")
            val gemini = """{"candidates":[{"content":{"parts":[{"text":"測試文字"}]}}]}"""
            val whisper = """{"text":"測試文字"}"""
            val chat = """{"choices":[{"message":{"content":"測試文字"}}]}"""
            val body = when (host) { GEMINI -> gemini; DASHSCOPE -> chat; else -> whisper }
            return CloudASR.Response(code, body.toByteArray())
        }
    }

    private companion object {
        const val GEMINI = "generativelanguage.googleapis.com"
        const val GROQ = "api.groq.com"
        const val OPENAI = "api.openai.com"
        const val DASHSCOPE = "dashscope.aliyuncs.com"
    }

    /** 跟鍵盤按停時同一串步驟：選路、挑備援、送出。回傳錄音到過的地方。 */
    private fun destinations(selected: Provider, setting: String, keys: Map<Provider, String>,
                             answer: (String) -> Int = { 200 }): List<String> {
        val services = FakeServices(answer)
        val (provider, key) = CloudASR.pickRoute(selected, setting, keys::get) ?: return emptyList()
        CloudASR.transcribe(speech, "zh-TW", emptyList(), provider, key, transport = services,
            fallbackProviders = CloudASR.pickBackups(selected, provider, setting, keys::get))
        return services.visited.distinct()
    }

    @Test fun backupOffSendsOnlyToTheChosenService() {
        assertEquals(listOf(GROQ), destinations(Provider.GROQ, "off", everyKey))
        // 選的那家沒有 key，另一家有：不准拿去用。
        assertEquals(emptyList<String>(), destinations(Provider.GROQ, "off", only(Provider.GEMINI, Provider.OPENAI)))
        // Claude 和自訂端點不能辨識語音：一樣不准換到別家。
        assertEquals(emptyList<String>(), destinations(Provider.CLAUDE, "off", everyKey))
        assertEquals(emptyList<String>(), destinations(Provider.CUSTOM, "off", everyKey))
        // 選的那家忙不過來或連不上，也不換家。
        assertEquals(listOf(GROQ), destinations(Provider.GROQ, "off", everyKey) { 429 })
        assertEquals(listOf(GROQ), destinations(Provider.GROQ, "off", everyKey) { 0 })
    }

    @Test fun oneNamedBackupIsTheOnlyOtherPlace() {
        val busy = { host: String -> if (host == OPENAI) 200 else 429 }
        assertEquals(listOf(GROQ, OPENAI), destinations(Provider.GROQ, "openai", everyKey, busy))
        assertEquals(listOf(OPENAI), destinations(Provider.CLAUDE, "openai", everyKey))
        assertEquals(listOf(OPENAI), destinations(Provider.GROQ, "openai", only(Provider.GEMINI, Provider.OPENAI)))
        // 指定的那家沒有 key，或本身不能辨識：停在手機上，不找第三家。
        assertEquals(emptyList<String>(), destinations(Provider.CLAUDE, "openai", only(Provider.GEMINI, Provider.GROQ)))
        assertEquals(emptyList<String>(), destinations(Provider.GROQ, "claude", only(Provider.CLAUDE, Provider.GEMINI)))
        // 指定的那家頂上來之後又失敗，也到此為止。
        assertEquals(listOf(OPENAI), destinations(Provider.CLAUDE, "openai", everyKey) { 429 })
    }

    @Test fun automaticBackupTriesOneMoreAndStops() {
        assertEquals(listOf(GROQ), destinations(Provider.GROQ, "auto", everyKey))
        assertEquals(listOf(GROQ, GEMINI), destinations(Provider.GROQ, "auto", everyKey) { if (it == GROQ) 429 else 200 })
        // 只多試一家（同 iPhone 的 orderedCandidates）：Gemini 也不行就停，不會一路送到第三家。
        assertEquals(listOf(GROQ, GEMINI), destinations(Provider.GROQ, "auto", everyKey) { 429 })
        assertEquals(listOf(GEMINI), destinations(Provider.CLAUDE, "auto", everyKey))
        assertEquals(listOf(OPENAI), destinations(Provider.GROQ, "auto", only(Provider.OPENAI)))
        // 頂上來的那家就是最後一家（同 iOS：a promoted backup is the final candidate）。
        assertEquals(listOf(GEMINI), destinations(Provider.CLAUDE, "auto", everyKey) { 429 })
        assertEquals(emptyList<String>(), destinations(Provider.CLAUDE, "auto", only(Provider.CLAUDE)))
    }

    @Test fun segmentsAndTheResendStayWithTheSameService() {
        for ((selected, setting, keys, host) in listOf(
            Case(Provider.GROQ, "off", everyKey, GROQ), Case(Provider.GROQ, "auto", everyKey, GROQ),
            Case(Provider.CLAUDE, "openai", everyKey, OPENAI)
        )) for (code in listOf(200, 429, 500)) {
            val services = FakeServices { code }
            val (provider, key) = CloudASR.pickRoute(selected, setting, keys::get)!!
            val live = LiveCloudASR(provider, key, "zh-TW", emptyList(), transport = services)
            live.submit(speech); live.submit(speech)
            live.finish(last = speech, whole = FloatArray(96_000) { speech[it % speech.size] })
            assertEquals("$selected/$setting/$code", setOf(host), services.visited.toSet())
        }
        assertNull(CloudASR.pickRoute(Provider.CLAUDE, "off", everyKey::get))
    }

    /** 邊錄邊傳的那一條：選的那家出錯時，整段改送允許的備援；連不上網就不再試（同一條網路）。 */
    @Test fun segmentsHandTheWholeRecordingToTheAllowedBackup() {
        fun visited(setting: String, code: Int): List<String> {
            val services = FakeServices { if (it == GROQ) code else 200 }
            val (provider, key) = CloudASR.pickRoute(Provider.GROQ, setting, everyKey::get)!!
            val live = LiveCloudASR(provider, key, "zh-TW", emptyList(), transport = services, backups = CloudASR.pickBackups(Provider.GROQ, provider, setting, everyKey::get))
            live.submit(speech)
            live.finish(last = speech, whole = FloatArray(64_000) { speech[it % speech.size] })
            return services.visited.distinct()
        }
        for (code in listOf(401, 429, 500)) {
            assertEquals("off $code", listOf(GROQ), visited("off", code))
            assertEquals("openai $code", listOf(GROQ, OPENAI), visited("openai", code))
            assertEquals("auto $code", listOf(GROQ, GEMINI), visited("auto", code))
        }
        assertEquals(listOf(GROQ), visited("openai", 0))
    }

    /** 按了✕：主服務這時才回錯誤，錄音也不准再送備援。整段一次送、邊錄邊傳兩條都驗。 */
    @Test fun afterCancellingNothingGoesToTheBackup() {
        for (live in listOf(false, true)) {
            val asked = CountDownLatch(1); val answer = CountDownLatch(1)
            val visited = Collections.synchronizedList(ArrayList<String>())
            val slow = CloudASR.Transport { request, _ ->
                visited += URI(request.url).host
                asked.countDown()
                // 真的連線不理會中斷：等到伺服器回應為止，中斷的記號留著。
                var interrupted = false
                while (true) try { answer.await(5, TimeUnit.SECONDS); break } catch (e: InterruptedException) { interrupted = true }
                if (interrupted) Thread.currentThread().interrupt()
                CloudASR.Response(429, ByteArray(0))
            }
            val backups = listOf(Provider.OPENAI to "key-openai")
            val waiting = Thread {
                if (live) LiveCloudASR(Provider.GROQ, "k", "zh-TW", emptyList(), transport = slow, backups = backups).finish(last = null, whole = speech)
                else CloudASR.transcribe(speech, "zh-TW", emptyList(), Provider.GROQ, "k", transport = slow, fallbackProviders = backups)
            }
            waiting.start(); asked.await(5, TimeUnit.SECONDS)
            waiting.interrupt(); waiting.join(5_000)
            answer.countDown(); Thread.sleep(300)
            assertEquals("live=$live", listOf(GROQ), visited)
        }
    }

    /** 說話中途把備援關掉，或這一次已經取消：送出前那一刻再問一次。 */
    @Test fun turningBackupOffMidwayCounts() {
        for (allowed in listOf(true, false)) for (live in listOf(false, true)) {
            val services = FakeServices { if (it == GROQ) 429 else 200 }
            val backups = listOf(Provider.OPENAI to "key-openai")
            if (live) LiveCloudASR(Provider.GROQ, "k", "zh-TW", emptyList(), transport = services, backups = backups, allowed = { it == Provider.GROQ || allowed })
                .apply { submit(speech) }.finish(last = speech, whole = FloatArray(64_000) { speech[it % speech.size] })
            else CloudASR.transcribe(speech, "zh-TW", emptyList(), Provider.GROQ, "k", transport = services, fallbackProviders = backups, allowed = { it == Provider.GROQ || allowed })
            assertEquals("live=$live allowed=$allowed", if (allowed) listOf(GROQ, OPENAI) else listOf(GROQ), services.visited.distinct())
        }
    }

    /** 一開始就由備援頂上（選的那家沒 key），說到一半把備援關掉：後面的段和整段都不再送。 */
    @Test fun aPromotedBackupStopsWhenItIsTurnedOff() {
        for (live in listOf(false, true)) {
            var setting = "openai"
            val keys = only(Provider.OPENAI); val services = FakeServices()
            val gate = { p: Provider -> CloudASR.permits(Provider.GROQ, setting, p, keys::get) }
            val (provider, key) = CloudASR.pickRoute(Provider.GROQ, setting, keys::get)!!
            assertEquals(Provider.OPENAI, provider)
            if (live) {
                val session = LiveCloudASR(provider, key, "zh-TW", emptyList(), transport = services, allowed = gate)
                session.submit(speech); while (session.completedSegments == 0) Thread.sleep(5)
                setting = "off"; session.submit(speech)
                assertNull(session.finish(last = speech, whole = FloatArray(64_000) { speech[it % speech.size] }))
                assertEquals("只有關掉之前那一段", listOf(OPENAI), services.visited)
            } else {
                setting = "off"
                assertNull(CloudASR.transcribe(speech, "zh-TW", emptyList(), provider, key, transport = services, allowed = gate))
                assertEquals(emptyList<String>(), services.visited)
            }
        }
    }

    @Test fun onlyPermittedServicesMayReceiveAudio() {
        fun permitted(selected: Provider, setting: String) = Provider.entries.filter { CloudASR.permits(selected, setting, it, everyKey::get) }
        assertEquals(listOf(Provider.GROQ), permitted(Provider.GROQ, "off"))
        assertEquals(listOf(Provider.GROQ, Provider.OPENAI), permitted(Provider.GROQ, "openai"))
        assertEquals(listOf(Provider.GEMINI, Provider.GROQ), permitted(Provider.GROQ, "auto"))
        assertEquals(emptyList<Provider>(), permitted(Provider.CLAUDE, "off"))
    }

    /** 連不上網時多試一家備援，兩家共用同一個時限：等待不會加倍。 */
    @Test fun tryingTheBackupDoesNotDoubleTheWait() {
        val visited = Collections.synchronizedList(ArrayList<String>())
        val dead = CloudASR.Transport { request, leftMs ->
            visited += URI(request.url).host
            Thread.sleep(minOf(leftMs, if (visited.size == 1) 900L else leftMs)); throw IOException("timeout")
        }
        val started = System.nanoTime()
        assertNull(CloudASR.transcribe(speech, "zh-TW", emptyList(), Provider.GROQ, "k", transport = dead, fallbackProviders = listOf(Provider.OPENAI to "k")))
        val waited = (System.nanoTime() - started) / 1_000_000
        assertEquals(listOf(GROQ, OPENAI), visited)
        assertTrue("等了${waited}毫秒", waited < CloudASR.timeLimit(speech.size / 16_000.0) * 1000 + 700)
    }

    /** 選的那家剛拒絕一段：整段直接給備援，不再花時間試它一次。 */
    @Test fun aRefusedSegmentLeavesTheTimeToTheBackup() {
        val services = FakeServices { if (it == GROQ) 429 else 200 }
        val live = LiveCloudASR(Provider.GROQ, "k", "zh-TW", emptyList(), transport = services, backups = listOf(Provider.OPENAI to "key-openai"))
        live.submit(speech)
        assertEquals("測試文字", live.finish(last = speech, whole = FloatArray(64_000) { speech[it % speech.size] }))
        assertEquals(listOf(GROQ, OPENAI), services.visited)
    }

    @Test fun theReasonMatchesWhereNothingWasSent() {
        assertNull(CloudASR.blocked(Provider.GROQ, "off", everyKey::get))
        assertNull(CloudASR.blocked(Provider.CLAUDE, "auto", everyKey::get))
        assertEquals(CloudASR.Blocked.CANNOT_HEAR, CloudASR.blocked(Provider.CLAUDE, "off", everyKey::get))
        assertEquals(CloudASR.Blocked.NO_KEY, CloudASR.blocked(Provider.GROQ, "off", only(Provider.GEMINI)::get))
        assertEquals(CloudASR.Blocked.NO_BACKUP_KEY, CloudASR.blocked(Provider.GROQ, "openai", only(Provider.GEMINI)::get))
    }

    private data class Case(val selected: Provider, val setting: String, val keys: Map<Provider, String>, val host: String)
}
