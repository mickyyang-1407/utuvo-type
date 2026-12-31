package com.utuvo.type.core

import org.json.JSONArray
import org.json.JSONObject

/**
 * 聽寫歷史的檔案格式（純邏輯，不碰 Android；放 core 才能在電腦上測舊資料相容）。
 *
 * 相容性：舊檔只有 `time` / `raw` / `cleaned`，**沒有 duration** —— 讀不出時長不是錯誤，
 * 那一筆就當「不知道多長」（[Record.durationSec] = 0），整份歷史照樣讀得出來。
 */
object HistoryCodec {
    const val MAX = 500

    /** 已經過的毫秒數與這次校準的時間。舊檔沒有這組欄位，先依原來的time換算。 */
    data class Stamp(val boot: Int, val elapsed: Long, val wall: Long, val age: Long)
    data class Decoded(val records: List<Record>, val damaged: Boolean, val oversized: Boolean = false)

    data class Record(val time: Long, val raw: String, val cleaned: String, val durationSec: Int = 0,
                      val stamp: Stamp? = null) {
        /** 上限 100 小時：負數、零、亂寫的字串都當「未知」，不讓整份檔案讀不出來。 */
        fun normalized() = copy(durationSec = if (durationSec in 1..MAX_SECONDS) durationSec else 0)
    }

    const val MAX_SECONDS = 100 * 3600

    fun decode(text: String?) = decodeChecked(text).records

    /** 限時保留需區分空清單、斷檔，以及有部分資料缺少時間的檔案。 */
    fun decodeChecked(text: String?): Decoded {
        if (text == null) return Decoded(emptyList(), false)
        return runCatching {
            val input = org.json.JSONTokener(text)
            val a = input.nextValue() as JSONArray
            val records = (0 until a.length()).asSequence().mapNotNull { i ->
                val o = a.optJSONObject(i) ?: return@mapNotNull null
                val time = o.optLong("time", Long.MIN_VALUE)
                if (time == Long.MIN_VALUE) return@mapNotNull null
                Record(
                    time,
                    o.optString("raw"),
                    o.optString("cleaned"),
                    o.optInt("duration", 0),
                    o.optJSONObject("clock")?.let { clock ->
                        val stamp = Stamp(clock.optInt("boot", -1), clock.optLong("elapsed", -1L),
                            clock.optLong("wall", -1L), clock.optLong("age", -1L))
                        stamp.takeIf { it.elapsed >= 0 && it.wall >= 0 && it.age >= 0 }
                    }
                ).normalized()
            }.take(MAX).toList()
            Decoded(records, records.size != a.length() || input.nextClean() != '\u0000', a.length() > MAX)
        }.getOrElse { Decoded(emptyList(), true) }
    }

    fun encode(records: List<Record>): String {
        val a = JSONArray()
        for (r in records) {
            a.put(JSONObject().put("time", r.time).put("raw", r.raw).put("cleaned", r.cleaned)
                .apply {
                    if (r.durationSec > 0) put("duration", r.durationSec)
                    r.stamp?.let {
                        put("clock", JSONObject().put("boot", it.boot).put("elapsed", it.elapsed)
                            .put("wall", it.wall).put("age", it.age))
                    }
                })
        }
        return a.toString()
    }
}