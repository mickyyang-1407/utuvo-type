package com.utuvo.type

import com.utuvo.type.SmartCleanup.Provider
import java.io.File
import java.net.URI
import java.util.Collections
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 鍵盤上寫的「錄音送到哪」，跟假服務真的收到錄音的地方逐一對，三種語言的字串檔都走過。不打真網路。 */
class RecordingHintTest {
    private val speech = FloatArray(32_000) { if (it % 40 < 20) 0.2f else -0.2f }
    private val hosts = mapOf("generativelanguage.googleapis.com" to Provider.GEMINI, "api.groq.com" to Provider.GROQ,
        "api.openai.com" to Provider.OPENAI, "dashscope.aliyuncs.com" to Provider.DASHSCOPE)
    private val hearing = hosts.values.toList()
    private val settings = listOf("off", "auto") + hearing.map { it.id }
    private val keySets = (0 until 16).map { bits -> hearing.filterIndexed { i, _ -> bits shr i and 1 == 1 }.associateWith { "key-${it.id}" } }

    /** 每一家都回「現在不能用」，收下錄音的順序就是主要那家、備援那家。 */
    private fun reallySentTo(selected: Provider, setting: String, keys: Map<Provider, String>): List<Provider> {
        val visited = Collections.synchronizedList(ArrayList<String>())
        val (provider, key) = CloudASR.pickRoute(selected, setting, keys::get) ?: return emptyList()
        CloudASR.transcribe(speech, "zh-TW", emptyList(), provider, key,
            transport = object : CloudASR.Transport {
                override fun send(request: CloudASR.Request, remainingMs: Long): CloudASR.Response {
                    visited += URI(request.url).host; return CloudASR.Response(500, ByteArray(0))
                }
            }, fallbackProviders = CloudASR.pickBackups(selected, provider, setting, keys::get))
        return visited.distinct().map(hosts::getValue)
    }

    private fun strings(folder: String): Map<String, String> {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            for (at in listOf("src/main/res", "app/src/main/res")) File(dir, "$at/$folder/strings.xml").takeIf { it.isFile }?.let { f ->
                return Regex("""<string name="([^"]+)"[^>]*>(.*?)</string>""", RegexOption.DOT_MATCHES_ALL).findAll(f.readText())
                    .associate { it.groupValues[1] to it.groupValues[2].replace("\\'", "'") }
            }
            dir = dir.parentFile
        }
        error("找不到 $folder/strings.xml")
    }
    private val names = R.string::class.java.fields.associate { it.getInt(null) to it.name }
    private fun hintIn(folder: String, system: String): RecordingHint {
        val all = strings(folder)
        return RecordingHint({ id, args -> all.getValue(names.getValue(id)).format(*args) }, { system })
    }
    private val folders = mapOf("values" to "裝置端辨識", "values-zh-rCN" to "设备端识别", "values-en" to "On-device")

    @Test fun theSentenceNamesExactlyWhereTheRecordingGoes() {
        var checked = 0
        for ((folder, onlyOnPhone) in folders) {
            val hint = hintIn(folder, "SYSTEM")
            for (selected in Provider.entries) for (setting in settings) for (keys in keySets) {
                val sent = reallySentTo(selected, setting, keys)
                val recordingFor = CloudASR.pickRoute(selected, setting, keys::get)?.first
                val backups = recordingFor?.let { CloudASR.pickBackups(selected, it, setting, keys::get).map { b -> b.first } }.orEmpty()
                val why = if (recordingFor == null) "BLOCKED" else null
                for (onDevice in listOf(true, false)) for (recorded in listOf(true, false)) for (rewriting in listOf(null, "REWRITE")) {
                    val route = RecordingRoute.of(onDevice, recordingFor.takeIf { recorded }, backups)
                    val text = hint.dictating(route, why, rewriting)
                    val places = if (recorded) sent else emptyList()
                    val at = "$folder $selected/$setting/${keys.keys} onDevice=$onDevice recorded=$recorded：$text"
                    for (p in hearing) assertEquals(at, p in places, text.contains(hint.serviceName(p)))
                    assertEquals(at, !onDevice, text.contains("SYSTEM"))
                    if (places.size == 2) assertTrue(at, text.indexOf(hint.serviceName(places[0])) < text.indexOf(hint.serviceName(places[1])))
                    if (!onDevice || places.isNotEmpty()) assertFalse(at, text.contains(onlyOnPhone))
                    else if (rewriting == null && why == null) assertTrue(at, text.contains(onlyOnPhone))
                    if (why != null) assertTrue(at, text.contains("BLOCKED"))
                    assertFalse(at, text.contains("%"))
                    checked++
                }
            }
        }
        assertEquals(3 * 6 * 6 * 16 * 8, checked)
    }

    /** 翻譯不錄要送的那一份：只寫系統的語音服務，或什麼都不加。 */
    @Test fun translatingAddsOnlyTheSystemService() {
        for (folder in folders.keys) {
            val hint = hintIn(folder, "SYSTEM")
            assertEquals("DOING", hint.with("DOING", RecordingRoute.of(onDevice = true, null, listOf(Provider.GROQ))))
            val online = hint.with("DOING", RecordingRoute.of(onDevice = false, null, listOf(Provider.GROQ)))
            assertTrue(online, online.startsWith("DOING") && online.contains("SYSTEM") && !online.contains("Groq"))
        }
    }

    /** 雲端失敗後用的是系統的結果，系統可能是連網辨識的：不准說成裝置端。 */
    @Test fun fallingBackIsNotCalledOnDevice() {
        for (folder in folders.keys) for (key in listOf("hint_cloud_slow_fallback", "hint_cloud_failed_fallback")) {
            val text = strings(folder).getValue(key)
            for (word in listOf("裝置端", "设备端", "on-device")) assertFalse("$folder $key：$text", text.contains(word, ignoreCase = true))
        }
    }

    /** 沒有離線語音包時系統會連網聽：App 裡哪一句都不准說「完全在手機上」。 */
    @Test fun nothingInTheAppPromisesThatEverythingStaysOnThePhone() {
        val promises = listOf("完全本機", "完全在本机", "不連任何雲端", "不连接任何云端", "fully on-device", "no cloud calls", "nothing leaves",
            "系統辨識器（裝置端）", "系统识别器（手机端）", "改用手機辨識", "改用手机识别", "falls back to on-device if it fails")
        for (folder in folders.keys) for ((key, text) in strings(folder)) for (promise in promises)
            assertFalse("$folder $key：$text", text.contains(promise, ignoreCase = true))
    }

    @Test fun theLongestSentenceReadsNaturally() {
        val route = RecordingRoute(systemOnline = true, Provider.DASHSCOPE, Provider.GROQ)
        assertEquals("再點一下完成・音訊會送到Google和百鍊，百鍊失敗時再送Groq", hintIn("values", "Google").dictating(route, null, null))
        assertEquals("再点一下完成・音频会发送到Google和百炼，百炼失败时再发送到Groq", hintIn("values-zh-rCN", "Google").dictating(route, null, null))
        assertEquals("Tap again to finish · Audio goes to Google and Bailian, then Groq if Bailian fails", hintIn("values-en", "Google").dictating(route, null, null))
    }
}
