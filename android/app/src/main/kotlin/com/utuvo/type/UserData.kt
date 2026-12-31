package com.utuvo.type

import android.content.Context
import android.view.inputmethod.EditorInfo
import com.utuvo.type.core.DictionarySync
import com.utuvo.type.core.HistoryCodec
import com.utuvo.type.core.HistoryRetention
import com.utuvo.type.core.Normalizer
import com.utuvo.type.core.NormalizerOptions
import com.utuvo.type.core.TaiwanPhrases
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer

/**
 * 個人字典（同 iOS DictionaryStore）：兩種用法共用同一份資料。
 * ・新增詞彙：A→A，只當辨識提示（EXTRA_BIASING_STRINGS），比較容易聽對。
 * ・替換：聽到 A 一律改成 B（Normalizer 的 dictionary 階段）。
 * Android 鍵盤跟主 app 是同一個 app，直接共用 SharedPreferences，不需要 iOS 的 App Group。
 */
object DictionaryStore {
    private const val PREF = "dictionary"
    private const val FIELD = "entries"
    /** 同步用的完整紀錄（每筆時間＋刪除墓碑，見 core DictionarySync）；FIELD 是它的有效部分。 */
    private const val SYNC = "sync"

    private fun now() = System.currentTimeMillis() / 1000.0
    private fun prefs(c: Context) = c.getSharedPreferences(PREF, Context.MODE_PRIVATE)

    fun entries(c: Context): Map<String, String> {
        val raw = prefs(c).getString(FIELD, null) ?: return emptyMap()
        return runCatching { JSONObject(raw).let { o -> o.keys().asSequence().associateWith { o.getString(it) } } }.getOrDefault(emptyMap())
    }

    /** 同步紀錄；有人直接改過 entries（舊版、測試）就先對齊。 */
    @Synchronized
    fun syncState(c: Context): DictionarySync {
        val stored = prefs(c).getString(SYNC, null)?.let { runCatching { DictionarySync.decode(it) }.getOrNull() }
        val plain = entries(c)
        val state = stored?.reconcile(plain, now()) ?: DictionarySync.fromPlain(plain)
        if (state != stored) write(c, state)
        return state
    }

    private fun write(c: Context, state: DictionarySync) {
        prefs(c).edit().putString(SYNC, state.encode()).putString(FIELD, JSONObject(state.live).toString()).apply()
    }

    @Synchronized
    private fun update(c: Context, change: (DictionarySync) -> DictionarySync) = write(c, change(syncState(c)))

    /** output 空白＝詞彙（存成 A→A）。 */
    fun add(c: Context, source: String, output: String, origin: DictionarySync.Source = DictionarySync.Source.MANUAL) {
        if (source.isBlank()) return
        update(c) { it.set(source, output, now(), origin) }
    }

    fun remove(c: Context, source: String) = update(c) { it.remove(source, now()) }

    /** 字典頁用：每個詞的來源（舊資料＝手動）。 */
    fun sources(c: Context): Map<String, DictionarySync.Source> =
        syncState(c).entries.mapValues { it.value.source }

    /** 使用者把自動學到的詞刪掉／忽略 → 記進清單，同一組修正不會馬上又被學回來。 */
    private const val IGNORED = "ignored"

    private fun ignored(c: Context) = prefs(c).getStringSet(IGNORED, emptySet()).orEmpty()

    fun ignore(c: Context, wrong: String, right: String) {
        if (wrong.isBlank()) return
        prefs(c).edit().putStringSet(IGNORED, ignored(c) + keyOf(wrong, right)).apply()
    }

    fun unignore(c: Context, wrong: String, right: String) {
        prefs(c).edit().putStringSet(IGNORED, ignored(c) - keyOf(wrong, right)).apply()
    }

    fun isIgnored(c: Context, wrong: String, right: String) = keyOf(wrong, right) in ignored(c)

    private fun keyOf(wrong: String, right: String) = "$wrong\t$right"

    /** 匯出檔（含時間與刪除紀錄，另一台匯入時最後改的贏）。 */
    fun export(c: Context): String = syncState(c).pruned(now()).encode()

    /** 匯入：跟本機合併（最後改的贏）；回傳有幾個詞因此新增、修改或刪除。讀不懂的檔丟例外。 */
    fun import(c: Context, text: String): Int {
        val incoming = DictionarySync.decode(text)
        val before = entries(c)
        update(c) { it.merged(incoming) }
        val after = entries(c)
        return (before.keys + after.keys).count { before[it] != after[it] }
    }

    /** 詞彙排前、替換排後，各自照字母排（同 iOS）。 */
    fun sorted(c: Context): List<Pair<String, String>> =
        entries(c).toList().sortedWith(compareBy({ it.first != it.second }, { it.first }))

    /** 給辨識器的提示：詞彙本身＋替換後的寫法（使用者要的字）。 */
    fun biasing(c: Context): ArrayList<String> = ArrayList(entries(c).values.distinct())
}

/**
 * 聽寫歷史（同 iOS HistoryStore 語意）：新的在前、最多 500 筆，存 app 私有檔。
 * 檔案格式與舊資料相容的純邏輯在 core 的 `HistoryCodec`（放 core 才能在電腦上測）。
 */
object HistoryStore {
    const val MAX = HistoryCodec.MAX
    const val PRUNE_PENDING = -1

    /** durationSec：錄音秒數。**舊紀錄沒有這個欄位 → 0（未知）**，decode 不准因此失敗。 */
    data class Record(val time: Long, val raw: String, val cleaned: String, val durationSec: Int = 0) {
        // 時鐘校準資料不影響紀錄內容、匯出或相等判斷。
        internal var stamp: HistoryCodec.Stamp? = null
        // 只在讀取此版本的檔案時使用，不寫進逐字稿。
        internal var expiryMarker: Long = time

        internal fun sameEntry(other: Record): Boolean {
            if (this != other) return false
            val a = stamp ?: return other.stamp == null
            val b = other.stamp ?: return false
            // 同次開機的「已用時間減掉紀錄年齡」不受重新校正或回撥日期影響。
            return a.boot == b.boot && a.elapsed - a.age == b.elapsed - b.age
        }

        internal fun keptAt(retention: HistoryRetention, now: HistoryTime): Boolean =
            HistoryRetention.keeps(retention, -now.age(time, stamp), 0L)
    }

    private fun file(c: Context) = File(c.filesDir, "history.json")

    /**
     * 鍵盤（IME service）與主 app 是兩個行程元件、會同時寫同一個檔案：
     * 讀改寫整段一定要在同一把鎖裡，否則兩邊各自 load → save 會互相蓋掉。
     * 2026-10-13 修補：以前只有 append／remove／restore／applyRetention 標 `@Synchronized`
     * （各自鎖自己），`@Synchronized` 擋不住「A 的 load + B 的 save」交錯。
     */
    private val lock = HistoryRetentionSetting

    // 只留一個身分物件。清除和換期限會讓之前發出去的許可全部失效，改回來也一樣。
    internal class Permit
    private var currentPermit = Permit()
    internal fun invalidatePending() = synchronized(lock) { currentPermit = Permit() }

    internal fun permit(c: Context): Permit? = synchronized(lock) {
        currentPermit.takeIf { HistoryRetentionSetting.keepsNewRecords(HistoryRetentionSetting.setting(c)) }
    }

    /** 記住實際插入的時間，等排隊輪到自己時，在寫檔鎖內做最後一次核對。 */
    internal fun appendIfAllowed(c: Context, permit: Permit, at: HistoryTime,
                                 raw: String, cleaned: String, durationSec: Int = 0): Record? = synchronized(lock) {
        if (permit === currentPermit) appendLocked(c, raw, cleaned, durationSec, at) else null
    }

    /** 只補剛才確實存下的原話。刪除、過期、換過期限、時間重複或讀不到時都不能新增。 */
    internal fun completeIfPresent(c: Context, permit: Permit, expected: Record, result: String) = synchronized(lock) {
        if (permit !== currentPermit || expected.raw != expected.cleaned || result.isBlank()) return@synchronized false
        val now = HistoryTime.now(c)
        val records = load(c, now)
        if (permit !== currentPermit) return@synchronized false
        val item = records.singleOrNull { it.time == expected.time } ?: return@synchronized false
        if (expected.stamp == null || !item.sameEntry(expected)) return@synchronized false
        val replacement = item.copy(cleaned = result).also { it.stamp = item.stamp }
        pruneLocked(c, records.map { if (it === item) replacement else it }, now)
    }

    private val stagingName = Regex("""history\.json\.\d+\.tmp""")

    /** 只處理本功能的未完成寫入。跟寫檔共用同一把鎖，不刪正在使用的暫存。 */
    private fun removeStagingLocked(c: Context) {
        for (directory in listOf(c.filesDir, c.noBackupFilesDir)) {
            directory.listFiles { _, name -> stagingName.matches(name) }?.forEach { if (it.isFile) it.delete() }
        }
    }

    internal fun reconcile(c: Context) = synchronized(lock) {
        HistoryRetentionSetting.prepare(c)
        val retention = HistoryRetentionSetting.setting(c)
        if (retention != HistoryRetention.NONE) removeStagingLocked(c)
        load(c)
    }


    /** 檔案讀取失敗需稍後重試，跟讀成功但內容損壞分開處理。 */
    private data class Disk(val records: List<Record>, val damaged: Boolean, val hidden: Set<Long>, val oversized: Boolean)

    private fun readLocked(c: Context): Disk? {
        val file = file(c)
        val json: String?
        val hidden: Set<Long>
        try {
            json = if (file.exists()) file.readText() else null
            hidden = hidden(c)
        } catch (_: IOException) {
            return null
        }
        val decoded = HistoryCodec.decodeChecked(json)
        val times = decoded.records.groupingBy { it.time }.eachCount()
        val records = decoded.records.mapIndexed { index, item ->
            Record(item.time, item.raw, item.cleaned, item.durationSec).also {
                it.stamp = item.stamp
                // 清理未能寫回時原檔順序不變。相同毫秒的多筆才用負數記號，低九位存原檔位置
                // （最多 500 筆）。保留原有時間戳記號與 4 KiB 預留檔，兩者都不含口述內容。
                if (times.getValue(item.time) > 1 && item.time in 0..(Long.MAX_VALUE ushr 9)) {
                    it.expiryMarker = Long.MIN_VALUE or (item.time shl 9) or index.toLong()
                }
            }
        }
        return Disk(records, decoded.damaged, hidden, decoded.oversized)
    }

    private const val EXPIRED = "expiredPendingRemoval"
    private fun preferences(c: Context) = c.getSharedPreferences("history", Context.MODE_PRIVATE)
    // 每份歷史預留一頁，只在重寫和偏好儲存都失敗時原地記下過期時間戳。
    // 這時磁碟可能已經滿了，不能等到清理時才要求建立新檔。檔案不含任何文字。
    private fun reserve(c: Context) = File(c.filesDir, "history.expiry")
    private const val RESERVED_BYTES = 4096

    private fun hidden(c: Context): Set<Long> = buildSet {
        preferences(c).getStringSet(EXPIRED, null)?.mapNotNullTo(this) { it.toLongOrNull() }
        val marker = reserve(c)
        if (marker.exists()) {
            // 頁首是筆數，其後是Long時間戳。斷檔只讀完整項目，不能讓壞頁阻擋原檔的到期清理。
            val data = ByteArray(minOf(marker.length(), RESERVED_BYTES.toLong()).toInt())
            RandomAccessFile(marker, "r").use { it.readFully(data) }
            if (data.size < RESERVED_BYTES && data.all { it == 0.toByte() }) {
                resetReserve(c)
            } else if (data.size >= Int.SIZE_BYTES) {
                val bytes = ByteBuffer.wrap(data)
                val count = bytes.int
                val available = minOf(MAX, bytes.remaining() / Long.SIZE_BYTES)
                repeat(if (count in 0..available) count else available) { add(bytes.long) }
            }
        }
    }

    private fun resetReserve(c: Context) {
        val marker = reserve(c)
        if (!file(c).exists()) {
            marker.delete()
            return
        }
        try {
            // 一般讀寫不重寫已經備妥的空白頁。
            RandomAccessFile(marker, "rw").use {
                if (it.length() == RESERVED_BYTES.toLong() && it.readInt() == 0) return
                it.seek(0)
                it.write(ByteArray(RESERVED_BYTES))
                if (it.length() > RESERVED_BYTES) it.setLength(RESERVED_BYTES.toLong())
            }
        } catch (_: IOException) {
            // 沒能預留空間時仍可用偏好設定，不能讓半成品擋住有效歷史。
            if (marker.length() != RESERVED_BYTES.toLong()) marker.delete()
        }
    }

    /** 重寫失敗時只記錄過期的時間戳，不另存逐字稿。清除成功後才移除這份標記。 */
    private fun rememberExpired(c: Context, expired: List<Record>) {
        val prefs = preferences(c)
        if (expired.isEmpty()) {
            if (prefs.contains(EXPIRED)) prefs.edit().remove(EXPIRED).commit()
            resetReserve(c)
            return
        }
        val times = expired.mapTo(mutableSetOf()) { it.expiryMarker.toString() }
        if (prefs.edit().putStringSet(EXPIRED, times).commit()) return
        val bytes = ByteBuffer.allocate(RESERVED_BYTES).putInt(times.size)
        times.forEach { bytes.putLong(it.toLong()) }
        try {
            RandomAccessFile(reserve(c), "rw").use {
                it.write(bytes.array())
                it.fd.sync()
            }
        } catch (_: IOException) {
            // 連原地寫入也被系統拒絕。SharedPreferences仍保留程序內標記，原清理排程會再試。
        }
    }

    private data class Pruned(val kept: List<Record>, val deleted: Int)

    /** 切換期限時同時套用原期限，避免先把已過期的資料放回清單。 */
    private fun prune(c: Context, disk: Disk, time: HistoryTime, previous: HistoryRetention,
                      retention: HistoryRetention = previous): Pruned {
        val (expired, keep) = disk.records.partition {
            it.time in disk.hidden || it.expiryMarker in disk.hidden || !it.keptAt(previous, time) || !it.keptAt(retention, time)
        }
        val timed = previous != HistoryRetention.FOREVER || retention != HistoryRetention.FOREVER
        val repair = disk.oversized || timed && (disk.damaged || keep.any { time.needsCalibration(it.stamp) })
        val deleted = if (expired.isEmpty() && !repair) true else pruneLocked(c, keep, time)
        if (repair && deleted) keep.forEach { it.stamp = time.calibrate(it.time, it.stamp) }
        if (expired.isNotEmpty() || repair || disk.hidden.isNotEmpty()) {
            rememberExpired(c, if (deleted) emptyList() else expired)
        }
        return Pruned(keep, if (deleted) expired.size else PRUNE_PENDING)
    }

    fun load(c: Context): List<Record> = load(c, HistoryTime.now(c))

    internal fun load(c: Context, time: HistoryTime): List<Record> = synchronized(lock) {
        val persisted = HistoryRetentionSetting.retry(c)
        val retention = HistoryRetentionSetting.setting(c)
        if (retention == HistoryRetention.NONE) {
            if (HistoryRetentionSetting.readable(c)) {
                clear(c)
            } else {
                // 備用檔讀不到時不展示、不加寫。仍按上次明確記下的期限刪除已逾期資料。
                val limit = HistoryRetentionSetting.lastSaved(c)
                if (limit != null) readLocked(c)?.let { prune(c, it, time, limit) }
            }
            if (!persisted) HistoryExpiry.schedule(c, emptyList(), retention, retry = true)
            return@synchronized emptyList()
        }
        val disk = readLocked(c)
        if (disk == null) {
            HistoryExpiry.schedule(c, emptyList(), retention, retry = true)
            return@synchronized emptyList()
        }
        val result = prune(c, disk, time, retention)
        if (retention != HistoryRetention.FOREVER || result.deleted == PRUNE_PENDING || !persisted)
            HistoryExpiry.schedule(c, result.kept, retention, retry = !persisted || result.deleted == PRUNE_PENDING, now = time)
        result.kept
    }

    fun append(c: Context, raw: String, cleaned: String, durationSec: Int = 0) = synchronized(lock) {
        appendLocked(c, raw, cleaned, durationSec, HistoryTime.now(c))
        Unit
    }

    private fun appendLocked(c: Context, raw: String, cleaned: String, durationSec: Int, inserted: HistoryTime): Record? {
        val retention = HistoryRetentionSetting.setting(c)
        if (!HistoryRetentionSetting.keepsNewRecords(retention)) {
            load(c)
            return null
        }
        val now = HistoryTime.now(c)
        val new = Record(inserted.wall, raw, cleaned, durationSec.coerceAtLeast(0)).also {
            it.stamp = inserted.calibrate(inserted.wall, null)
        }
        if (!new.keptAt(retention, now)) return null
        val disk = readLocked(c)
        if (disk == null) {
            HistoryExpiry.schedule(c, emptyList(), retention, retry = true)
            return null
        }
        val (expired, current) = disk.records.partition {
            it.time in disk.hidden || it.expiryMarker in disk.hidden || !it.keptAt(retention, now)
        }
        val records = (listOf(new) + current).take(MAX)
        val saved = pruneLocked(c, records, now)
        rememberExpired(c, if (saved) emptyList() else expired)
        val persisted = HistoryRetentionSetting.retry(c)
        if (retention != HistoryRetention.FOREVER || !persisted)
            HistoryExpiry.schedule(c, if (saved) records else current, retention, retry = !saved || !persisted, now = now)
        return new.takeIf { saved && current.none { it.time == new.time } }
    }

    /** 最後一筆直接刪檔。還有有效紀錄時，重寫失敗須保住原檔，稍後再清。 */
    private fun pruneLocked(c: Context, keep: List<Record>, now: HistoryTime): Boolean {
        if (keep.isEmpty()) {
            val history = file(c)
            return !history.exists() || history.delete()
        }
        return try {
            saveLocked(c, keep, now)
            true
        } catch (_: java.io.IOException) {
            false
        }
    }

    fun remove(c: Context, time: Long): Boolean = remove(c, time, null)

    internal fun remove(c: Context, expected: Record): Boolean = remove(c, expected.time, expected)

    private fun remove(c: Context, time: Long, expected: Record?): Boolean = synchronized(lock) {
        val retention = HistoryRetentionSetting.setting(c)
        val now = HistoryTime.now(c)
        val disk = readLocked(c) ?: return@synchronized false
        val current = prune(c, disk, now, retention)
        // 同毫秒可能有兩筆，或使用者滑動時這列已被新結果取代。只移除選中的一項。
        val chosen = if (expected == null) current.kept.singleOrNull { it.time == time }
            else current.kept.firstOrNull { it.sameEntry(expected) }
        if (chosen == null) {
            HistoryExpiry.schedule(c, current.kept, retention, retry = current.deleted == PRUNE_PENDING, now = now)
            return@synchronized false
        }
        val keep = current.kept.filterNot { it === chosen }
        val removed = pruneLocked(c, keep, now)
        if (removed) rememberExpired(c, emptyList())
        HistoryExpiry.schedule(c, if (removed) keep else current.kept, retention,
            retry = !removed && current.deleted == PRUNE_PENDING, now = now)
        removed
    }

    fun clear(c: Context): Boolean = synchronized(lock) {
        invalidatePending()
        removeStagingLocked(c)
        val deleted = pruneLocked(c, emptyList(), HistoryTime.now(c))
        if (deleted) rememberExpired(c, emptyList())
        HistoryExpiry.schedule(c, emptyList(), HistoryRetention.NONE, retry = !deleted)
        deleted
    }

    /** 原樣寫回（含時間）；測試還原使用者紀錄用。 */
    fun restore(c: Context, records: List<Record>) = synchronized(lock) {
        val saved = records.take(MAX)
        val now = HistoryTime.now(c)
        saveLocked(c, saved, now)
        rememberExpired(c, emptyList())
        HistoryExpiry.schedule(c, saved, HistoryRetentionSetting.setting(c), now = now)
    }

    /** 確認後才換期限。傳回實際清除筆數，仍有舊檔待清時傳回[PRUNE_PENDING]。 */
    fun applyRetention(c: Context, retention: HistoryRetention = HistoryRetentionSetting.setting(c)): Int =
        synchronized(lock) {
            val now = HistoryTime.now(c)
            val disk = readLocked(c)
            val previous = HistoryRetentionSetting.setting(c)
            if (retention == HistoryRetention.NONE || previous == HistoryRetention.NONE) {
                if (!HistoryRetentionSetting.readable(c) && retention != HistoryRetention.NONE)
                    return@synchronized PRUNE_PENDING
                // 停止新增要先落盤，恢復保留則要先確認以前的紀錄都已清除。
                val stopped = retention != HistoryRetention.NONE || HistoryRetentionSetting.set(c, retention)
                val removed = clear(c)
                val ok = removed && stopped && (retention == HistoryRetention.NONE || HistoryRetentionSetting.set(c, retention))
                if (!ok) HistoryExpiry.schedule(c, emptyList(), HistoryRetention.NONE, retry = true)
                return@synchronized if (ok) disk?.records.orEmpty().size else PRUNE_PENDING
            }
            val result = disk?.let { prune(c, it, now, previous, retention) } ?: Pruned(emptyList(), PRUNE_PENDING)
            val pending = result.deleted == PRUNE_PENDING
            fun cutoff(limit: HistoryRetention) = HistoryRetention.cutoffMillis(limit, 0L) ?: Long.MIN_VALUE
            val applied = if (pending && cutoff(previous) > cutoff(retention)) previous else retention
            val persisted = HistoryRetentionSetting.set(c, applied)
            HistoryExpiry.schedule(c, result.kept, HistoryRetentionSetting.setting(c), retry = pending || !persisted, now = now)
            if (persisted) result.deleted else PRUNE_PENDING
        }

    /** 新期限會額外移除幾筆，供確認對話框使用。 */
    fun expiredCount(c: Context, retention: HistoryRetention): Int = synchronized(lock) {
        val now = HistoryTime.now(c)
        load(c, now).count { !it.keptAt(retention, now) }
    }

    private fun saveLocked(c: Context, records: List<Record>, now: HistoryTime) {
        val json = HistoryCodec.encode(records.map {
            HistoryCodec.Record(it.time, it.raw, it.cleaned, it.durationSec, now.calibrate(it.time, it.stamp))
        })
        // tmp 檔名帶 thread id：即使有漏網的並行寫，也不會搶同一個 tmp。
        val tmp = File(c.noBackupFilesDir, "history.json.${Thread.currentThread().id}.tmp")
        try {
            tmp.writeText(json)
            if (!tmp.renameTo(file(c))) throw java.io.IOException("history replace failed")
        } finally {
            tmp.delete()
        }
    }
}

/** 歷史保留期限的設定（只砍歷史紀錄；**每日計數永遠保留**）。 */
object HistoryRetentionSetting {
    private const val PREF = "history"
    private const val KEY = "retention"

    // 一個位元組，0 表示偏好已寫入。編號固定，不依賴 enum 順序，永遠不存口述文字。
    private val codes = listOf(HistoryRetention.NONE, HistoryRetention.DAY, HistoryRetention.WEEK,
        HistoryRetention.MONTH, HistoryRetention.YEAR, HistoryRetention.FOREVER)
    private fun marker(c: Context) = File(c.filesDir, "history.retention")
    private fun preferences(c: Context) = c.getSharedPreferences(PREF, Context.MODE_PRIVATE)
    private fun saved(c: Context) = HistoryRetention.parse(preferences(c).getString(KEY, null))
    private val blocked = mutableMapOf<File, HistoryRetention>()

    /** 舊版升級也先預留位置。絕不蓋過未完成的選擇或損壞的記號。 */
    internal fun prepare(c: Context) {
        val file = marker(c)
        if (file !in blocked && !file.exists()) mark(c, null)
    }

    internal fun lastSaved(c: Context): HistoryRetention? {
        val id = preferences(c).getString(KEY, null) ?: return null
        return codes.firstOrNull { it.id == id }
    }

    private fun pending(c: Context): HistoryRetention? {
        val file = marker(c)
        blocked[file]?.let { return it }
        if (!file.exists()) return null
        val code = RandomAccessFile(file, "r").use { it.read() }
        if (code == 0) return null
        return codes.getOrNull(code - 1) ?: throw IOException("unknown retention marker")
    }

    private fun mark(c: Context, limit: HistoryRetention?): Boolean {
        val file = marker(c)
        return try {
            RandomAccessFile(file, "rw").use {
                it.write(if (limit == null) 0 else codes.indexOf(limit) + 1)
                it.fd.sync()
            }
            blocked.remove(file)
            true
        } catch (_: IOException) {
            if (limit != null) blocked[file] = limit
            false
        }
    }

    internal fun readable(c: Context) = try { pending(c); true } catch (_: IOException) { false }

    /** 標記讀不出時暫停讀寫，不假設永久，也不因讀取失敗直接刪除。 */
    @Synchronized fun setting(c: Context): HistoryRetention = try {
        pending(c) ?: saved(c)
    } catch (_: IOException) { HistoryRetention.NONE }

    @Synchronized internal fun retry(c: Context): Boolean = try {
        pending(c)?.let { set(c, it) } ?: true
    } catch (_: IOException) { false }

    @Synchronized fun set(c: Context, retention: HistoryRetention): Boolean {
        val previous = setting(c)
        if (previous == HistoryRetention.NONE && retention != previous) {
            // 即使兩次設定之間完全沒有讀寫，也不能讓舊檔跟著重新開放。讀不到標記時維持關閉。
            if (!readable(c) || !HistoryStore.clear(c)) return false
        }
        if (previous != retention) HistoryStore.invalidatePending()
        val strict = minOf(previous, retention, compareBy { codes.indexOf(it) })
        val marked = mark(c, strict)
        val prefs = preferences(c)
        // 每次都改一個旗標，以免前次 commit 失敗卻改了記憶體快取，相同值重試時略過磁碟。
        val edit = prefs.edit()
        edit.putString(KEY, retention.id)
        edit.putBoolean("limitWrite", !prefs.getBoolean("limitWrite", false))
        if (!edit.commit()) return false
        if (!marked && !marker(c).exists()) {
            blocked.remove(marker(c))
            return true
        }
        return mark(c, null)
    }

    /** 「不保留」連新紀錄都不寫。 */
    fun keepsNewRecords(r: HistoryRetention) = r != HistoryRetention.NONE

    /** 這筆時間留不留（純邏輯在 core 的 `HistoryRetention.keeps`）。 */
    fun keeps(r: HistoryRetention, time: Long, now: Long) = HistoryRetention.keeps(r, time, now)

    /** 會被砍掉幾筆（給確認對話框講清楚會少幾筆）。 */
    fun expiredCount(times: List<Long>, r: HistoryRetention, now: Long) = HistoryRetention.expiredCount(times, r, now)
}

/**
 * 鍵盤辨識完的整理（同 iOS TranscriptGuard）：逐字硬轉的繁體修正＋台灣站名 → 台灣用語 →
 * 個人字典替換 → 贅詞／重複／自我修正／數字／標點（後三段由 Normalizer 決定）。
 * 系統語音與雲端辨識的回來文字都走這裡。
 */
object Dictation {
    fun clean(c: Context, raw: String,
              language: DictationLanguage = DictationLanguage.TRADITIONAL_CHINESE,
              variant: LanguageVariant = language.defaultVariant,
              numberedLists: Boolean = true): String {
        val localized = localize(c, raw, language, variant)
        val dictionary = DictionaryStore.entries(c)
        return cleanLocalized(localized, dictionary, VocabularyPacks.latinTermsForFixer(c, dictionary), numberedLists)
    }

    /**
     * [clean] 不需要 Context 的部分（測試用）：個人字典＋英文專名（core `LatinNameFixer`，常用英文字護欄在 core 裡，
     * FX-5）→ 贅詞／重複／自我修正／數字／標點。
     */
    internal fun cleanLocalized(localized: String, dictionary: Map<String, String>, latinTerms: List<String>,
                                numberedLists: Boolean = true): String =
        Normalizer(NormalizerOptions(
            dictionary = dictionary.filter { it.key != it.value },
            latinTerms = latinTerms,
            numberedLists = numberedLists,
        )).normalize(localized).cleaned

    /**
     * 照聽寫語言／變體決定用字（10-18 使用者：Pixel 選簡體，出來還是繁體——原本不分語言一律轉台灣繁體）。
     * 台灣繁體：逐字硬轉修正＋站名＋台灣用語；簡體：繁轉簡；香港：只轉繁體字形、不套台灣用語；其他語言不碰。
     */
    fun localize(c: Context, raw: String, language: DictationLanguage, variant: LanguageVariant): String = when {
        LanguageVariant.traditionalFixerTarget(variant, language.code) -> {
            ChineseFixers.configure(c)
            TaiwanPhrases.apply(ChineseFixers.fix(raw))
        }
        variant == LanguageVariant.ZH_CN -> transliterate(raw, "Hant-Hans")
        variant == LanguageVariant.ZH_HK -> transliterate(raw, "Hans-Hant")
        else -> raw
    }

    private fun transliterate(text: String, id: String): String = runCatching {
        android.icu.text.Transliterator.getInstance(id).transliterate(text)
    }.getOrDefault(text)
}

/** 輸入框能不能放換行：文字類、而且標了多行才可以（單行框插換行可能直接觸發送出）。 */
object FieldShape {
    /**
     * 編號清單（1. 2. 3.）只在能換行的框裡出：單行框收成一行會變成「1. 買菜 2. 煮飯」，
     * 那時保留整理前的頓號寫法（2026-10-22 W2-6 修正）。沒有欄位資訊（null）照多行處理。
     */
    fun allowsNumberedLists(inputType: Int?): Boolean = inputType == null || allowsLineBreaks(inputType)

    fun allowsLineBreaks(inputType: Int): Boolean =
        (inputType and android.text.InputType.TYPE_MASK_CLASS) == android.text.InputType.TYPE_CLASS_TEXT &&
            (inputType and (android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE or android.text.InputType.TYPE_TEXT_FLAG_IME_MULTI_LINE)) != 0

    /** 密碼與驗證碼欄位全面停用語音。普通數字與電話欄只限制脈絡，仍能口述。 */
    fun isSecret(inputType: Int, hintText: CharSequence? = null): Boolean {
        if (looksLikeSecret(hintText)) return true
        val variation = inputType and android.text.InputType.TYPE_MASK_VARIATION
        return when (inputType and android.text.InputType.TYPE_MASK_CLASS) {
            android.text.InputType.TYPE_CLASS_TEXT -> variation == android.text.InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                variation == android.text.InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                variation == android.text.InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
            android.text.InputType.TYPE_CLASS_NUMBER -> variation == android.text.InputType.TYPE_NUMBER_VARIATION_PASSWORD
            else -> false
        }
    }

    /**
     * 這個欄位可不可以把脈絡（App 名稱／前文／後文／hint）送到雲端整理服務。
     *
     * 2026-10-13 android-D 修正：以前只擋密碼，但 OTP／驗證碼欄位也是敏感資料——
     * 使用者正在輸入的六位數字會連同 hint 一起上傳。現在一律不送：
     * - TYPE_CLASS_NUMBER（數字欄，不論有沒有 password variation）
     * - TYPE_CLASS_PHONE（電話欄常拿來收驗證碼）
     * - 所有 password variation（文字與數字）
     * - hintText 含驗證碼關鍵字（不分大小寫；中文與英文都擋）
     *
     * 一般文字欄與 Email 欄照舊允許（Email 欄在 SmartCleanupTest 有既測試）。
     */
    fun allowsContext(inputType: Int, hintText: CharSequence? = null): Boolean {
        if (isSecret(inputType, hintText)) return false
        val fieldClass = inputType and android.text.InputType.TYPE_MASK_CLASS
        return fieldClass != android.text.InputType.TYPE_CLASS_NUMBER && fieldClass != android.text.InputType.TYPE_CLASS_PHONE
    }

    /** hint 提到驗證碼／密碼／PIN，就當成敏感欄位（不分大小寫，中英文都看）。 */
    fun looksLikeSecret(hintText: CharSequence?): Boolean {
        val text = hintText?.toString()?.lowercase() ?: return false
        if (text.isBlank()) return false
        if (SECRET_HINTS_CJK.any { it in text } || SECRET_PHRASES.any { it in text }) return true
        // 英文單字整詞比對：「Zip code」「Promo code」「Pinterest」不算（誤擋跟漏擋一樣是缺陷）。
        val words = text.split(Regex("[^a-z0-9]+")).toSet()
        return SECRET_WORDS.any { it in words }
    }

    private val SECRET_HINTS_CJK = listOf("驗證碼", "验证码", "密碼", "密码", "安全碼", "安全码")
    private val SECRET_WORDS = setOf("otp", "totp", "2fa", "password", "passcode", "passwd", "pin")
    private val SECRET_PHRASES = listOf(
        "verification code", "security code", "one-time", "one time code", "sms code", "auth code",
        "authentication code", "access code", "confirmation code", "login code",
        "your code", "enter the code", "digit code"
    )
}

/** Matches iOS tone handling while adding action-specific hints where Android exposes editor intent. */
internal object FieldToneHint {
    enum class Kind { DOCUMENT, CHAT, SEARCH }

    fun infer(info: EditorInfo?): Kind {
        val action = info?.imeOptions?.and(EditorInfo.IME_MASK_ACTION) ?: EditorInfo.IME_ACTION_NONE
        return when (action) {
            EditorInfo.IME_ACTION_SEND -> Kind.CHAT
            EditorInfo.IME_ACTION_SEARCH, EditorInfo.IME_ACTION_GO -> Kind.SEARCH
            else -> Kind.DOCUMENT
        }
    }

    fun prompt(info: EditorInfo?): String? = when (infer(info)) {
        Kind.DOCUMENT -> null
        Kind.CHAT -> "短訊息欄位：保持自然、直接；單句末尾不加句號。"
        Kind.SEARCH -> "搜尋／前往欄位：保留精簡查詢，不加說明或回答。"
    }

    /**
     * 最後一句不加句號（2026-10-02 使用者：不要每句、最後都用句號，很 AI；同 iOS ToneHint.apply）。
     * 以前只有聊天框的單句訊息；現在所有欄位，分段長文（有換行）照原樣。
     */
    fun apply(text: String, kind: Kind): String = com.utuvo.type.core.SentenceMood.dropFinalPeriod(text)
}
