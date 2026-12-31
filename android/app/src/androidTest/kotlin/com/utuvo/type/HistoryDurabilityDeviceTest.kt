package com.utuvo.type

import android.content.ContextWrapper
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.core.HistoryRetention
import java.io.File
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class HistoryDurabilityDeviceTest {
    private val app = InstrumentationRegistry.getInstrumentation().targetContext
    private val prefs = PrefsSnapshot(app, "history")
    private val saved = HistoryStore.load(app)
    private val file = File(app.filesDir, "history.json")
    private val hour = 3_600_000L
    private lateinit var start: HistoryTime

    @Before fun setup() {
        HistoryRetentionSetting.set(app, HistoryRetention.DAY)
        HistoryStore.clear(app)
        HistoryStore.append(app, "synthetic-raw", "synthetic-result")
        start = HistoryTime.now(app)
    }

    @After fun restore() {
        prefs.restore()
        HistoryStore.restore(app, saved)
    }

    /** 使用者刪掉第一筆，同次開機把時鐘調回去，又說一次完全一樣的話。 */
    @Test fun reviewLateWritingCannotChangeAnIdenticalNewEntryAfterClockRollback() {
        val first = requireNotNull(HistoryStore.permit(app))
        val at = start.copy(wall = start.wall - 10_000, elapsed = start.elapsed - 2_000)
        val old = requireNotNull(HistoryStore.appendIfAllowed(app, first, at, "demo", "demo"))
        assertTrue(HistoryStore.remove(app, at.wall))
        val fresh = requireNotNull(HistoryStore.permit(app))
        val again = at.copy(elapsed = start.elapsed)
        val new = requireNotNull(HistoryStore.appendIfAllowed(app, fresh, again, "demo", "demo"))
        assertFalse("舊回覆不能寫到另一筆同時刻、同原話的紀錄", HistoryStore.completeIfPresent(app, first, old, "stale"))
        assertEquals("demo", HistoryStore.load(app).first().cleaned)
        assertTrue(HistoryStore.completeIfPresent(app, fresh, new, "new result"))
        assertEquals("new result", HistoryStore.load(app).first().cleaned)
    }

    @Test fun reviewLateWritingSurvivesCalibrationAndUnrelatedRemoval() {
        val permit = requireNotNull(HistoryStore.permit(app))
        val placed = start.copy(wall = start.wall - 8_000, elapsed = start.elapsed - 1_500)
        val entry = requireNotNull(HistoryStore.appendIfAllowed(app, permit, placed, "demo", "demo"))
        val other = HistoryStore.load(app).last()
        assertTrue(HistoryStore.remove(app, other.time))
        assertTrue(HistoryStore.completeIfPresent(app, permit, entry, "only me"))
        assertEquals("only me", HistoryStore.load(app).single().cleaned)
    }

    @Test fun reviewHistoryRemovalNeedsMoreThanAnAmbiguousTime() {
        val one = HistoryStore.Record(start.wall, "raw 1", "demo 1")
        val two = HistoryStore.Record(start.wall, "raw 2", "demo 2")
        HistoryStore.restore(app, listOf(one, two))
        val bytes = file.readBytes()
        assertFalse(HistoryStore.remove(app, start.wall))
        assertArrayEquals(bytes, file.readBytes())
        assertEquals(listOf(one, two), HistoryStore.load(app))
    }

    private fun expireOnlyTheOlderTwin(refusePreferences: Boolean) {
        val sameTime = start.wall - 23 * hour
        val older = HistoryStore.Record(sameTime, "expired-raw", "expired-words")
        val recent = HistoryStore.Record(sameTime, "fresh-raw", "fresh-words").also {
            // 手機回撥時鐘後，另一筆口述顯示同樣的時間，實際年齡不同。
            it.stamp = start.calibrate(start.wall, null)
        }
        HistoryStore.restore(app, listOf(recent, older))
        val blocked = object : ContextWrapper(app) {
            override fun getNoBackupFilesDir() = file
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
                val p = super.getSharedPreferences(name, mode)
                if (!refusePreferences) return p
                return object : SharedPreferences by p {
                    override fun edit(): SharedPreferences.Editor {
                        val delegate = p.edit()
                        return object : SharedPreferences.Editor by delegate {
                            override fun putStringSet(key: String?, values: MutableSet<String>?) = this
                            override fun commit() = false
                        }
                    }
                }
            }
        }
        val later = start.copy(wall = start.wall + 2 * hour, elapsed = start.elapsed + 2 * hour)
        assertEquals(listOf(recent), HistoryStore.load(blocked, later))
        assertTrue(file.readText().contains("expired-raw"))
        assertFalse(app.getSharedPreferences("history", 0).contains("expiredPendingRemoval") == refusePreferences)
        val reboot = start.copy(boot = start.boot + 1, elapsed = 1000)
        assertEquals("有待清記號時，不能刪除同時刻尚未到期的另一筆", listOf(recent), HistoryStore.load(app, reboot))
        assertFalse(file.readText().contains("expired-"))
        assertTrue(file.readText().contains("fresh-words"))
    }

    @Test fun reviewHistoryExpiryAfterBlockedWriteKeepsSameTimeTwin() = expireOnlyTheOlderTwin(false)
    @Test fun reviewHistoryExpiryAfterBothWritesBlockedKeepsSameTimeTwin() = expireOnlyTheOlderTwin(true)

    @Test fun androidCanDeliverBootCompletedToPrivateReceiver() {
        assertEquals(PackageManager.PERMISSION_GRANTED, app.checkSelfPermission(android.Manifest.permission.RECEIVE_BOOT_COMPLETED))
        val intent = Intent(Intent.ACTION_BOOT_COMPLETED).setPackage(app.packageName)
        val receivers = app.packageManager.queryBroadcastReceivers(intent, 0)
        assertTrue(receivers.any { it.activityInfo.name == HistoryExpiry::class.java.name && !it.activityInfo.exported })
    }

    @Test fun turningClockBackCannotExtendRetention() {
        val later = start.copy(wall = start.wall + 13 * hour, elapsed = start.elapsed + 25 * hour)
        assertTrue(HistoryStore.load(app, later).isEmpty())
        assertFalse(file.exists() && file.readText().contains("synthetic-"))
    }

    @Test fun turningClockForwardCannotDeleteRecentEntries() {
        val later = start.copy(wall = start.wall + 49 * hour, elapsed = start.elapsed + hour)
        assertEquals("synthetic-raw", HistoryStore.load(app, later).single().raw)
        assertTrue(file.readText().contains("synthetic-result"))
    }

    @Test fun rebootAfterLongPowerOffPrunesWithoutReaderInteraction() {
        val boot = start.copy(wall = start.wall + 48 * hour, elapsed = 1000, boot = start.boot + 1)
        assertTrue(HistoryStore.load(app, boot).isEmpty())
        assertFalse(file.exists() && file.readText().contains("synthetic-"))
    }

    @Test fun failedPruneAndClockRollbackCannotRestoreHiddenText() {
        val older = HistoryStore.Record(start.wall - 23 * hour, "remove-raw", "remove-output")
        val recent = HistoryStore.Record(start.wall - hour, "keep-raw", "keep-output")
        HistoryStore.restore(app, listOf(recent, older))
        val blocked = object : ContextWrapper(app) {
            override fun getNoBackupFilesDir(): File = file
        }
        val expired = start.copy(wall = start.wall + 2 * hour, elapsed = start.elapsed + 2 * hour)
        assertEquals(listOf(recent), HistoryStore.load(blocked, expired))
        assertTrue(file.readText().contains("remove-raw"))
        val back = expired.copy(wall = start.wall, elapsed = expired.elapsed + 1000)
        assertEquals(listOf(recent), HistoryStore.load(app, back))
        assertFalse(file.readText().contains("remove-"))
        assertTrue(file.readText().contains("keep-output"))
    }

    @Test fun failedPruneCannotResurfaceAfterRebootAndClockRollback() {
        val older = HistoryStore.Record(start.wall - 23 * hour, "remove-raw", "remove-output")
        val recent = HistoryStore.Record(start.wall - hour, "keep-raw", "keep-output")
        HistoryStore.restore(app, listOf(recent, older))
        val blocked = object : ContextWrapper(app) { override fun getNoBackupFilesDir(): File = file }
        assertEquals(listOf(recent), HistoryStore.load(blocked,
            start.copy(wall = start.wall + 2 * hour, elapsed = start.elapsed + 2 * hour)))
        assertEquals(listOf(recent), HistoryStore.load(app, start.copy(boot = start.boot + 1, elapsed = 1000)))
        assertFalse(file.readText().contains("remove-"))
    }

    @Test fun failedHistoryAndPreferenceWritesCannotResurrectExpiredEntriesAfterRestart() {
        val older = HistoryStore.Record(start.wall - 23 * hour, "remove-raw", "remove-output")
        val recent = HistoryStore.Record(start.wall - hour, "keep-raw", "keep-output")
        HistoryStore.restore(app, listOf(recent, older))
        var failedCommits = 0
        val blocked = object : ContextWrapper(app) {
            override fun getNoBackupFilesDir(): File = file
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
                val real = super.getSharedPreferences(name, mode)
                // 模擬寫入偏好失敗，重啟時只能讀到磁碟的舊值。
                return object : SharedPreferences by real {
                    override fun edit(): SharedPreferences.Editor {
                        val editor = real.edit()
                        return object : SharedPreferences.Editor by editor {
                            // 鏈式呼叫也須留在包裝器裡，否則會由真正的Editor寫入成功。
                            override fun putStringSet(key: String?, values: MutableSet<String>?): SharedPreferences.Editor {
                                editor.putStringSet(key, values)
                                return this
                            }

                            override fun commit(): Boolean {
                                failedCommits++
                                return false
                            }
                        }
                    }
                }
            }
        }
        assertEquals(listOf(recent), HistoryStore.load(blocked,
            start.copy(wall = start.wall + 2 * hour, elapsed = start.elapsed + 2 * hour)))
        assertTrue(file.readText().contains("keep-raw"))
        assertTrue(file.readText().contains("remove-raw"))
        val marker = File(app.filesDir, "history.expiry")
        val reserved = if (marker.isFile) marker.readBytes() else byteArrayOf()
        val savedInPreferences = app.getSharedPreferences("history", 0).contains("expiredPendingRemoval")
        assertEquals(listOf(recent), HistoryStore.load(app, start.copy(boot = start.boot + 1, elapsed = 1000)))
        assertEquals(1, failedCommits)
        assertFalse(savedInPreferences)
        assertEquals(4096, reserved.size)
        val buffer = java.nio.ByteBuffer.wrap(reserved)
        assertEquals(1, buffer.int)
        assertEquals(older.time, buffer.long)
        assertTrue(reserved.drop(buffer.position()).all { it == 0.toByte() })
        assertTrue(marker.readBytes().all { it == 0.toByte() })
        assertFalse(file.readText().contains("remove-"))
        assertTrue(file.readText().contains("keep-output"))
    }

    @Test fun oversizedHistoryCannotKeepMoreThanTheDisclosedLimit() {
        val array = org.json.JSONArray()
        repeat(HistoryStore.MAX + 15) { index ->
            array.put(org.json.JSONObject().put("time", start.wall - index).put("raw", "item-$index"))
        }
        file.writeText(array.toString())
        val records = HistoryStore.load(app)
        assertEquals(HistoryStore.MAX, records.size)
        assertEquals("item-0", records.first().raw)
        assertEquals("item-499", records.last().raw)
        assertEquals(HistoryStore.MAX, org.json.JSONArray(file.readText()).length())
        assertFalse("item-514" in file.readText())
    }

    @Test fun interruptedEmptyReserveCannotPreventFutureExpiry() {
        val reserve = File(app.filesDir, "history.expiry")
        // 模擬第一次預留空間被中斷。這份空白檔沒有任何過期標記。
        reserve.writeBytes(ByteArray(2))
        try {
            assertEquals("synthetic-raw", HistoryStore.load(app).single().raw)
            val later = start.copy(wall = start.wall + 25 * hour, elapsed = start.elapsed + 25 * hour)
            assertTrue(HistoryStore.load(app, later).isEmpty())
            assertFalse(file.exists() && "synthetic-raw" in file.readText())
        } finally {
            if (reserve.length() == 2L) reserve.delete()
        }
    }

    @Test fun damagedMarkerCannotKeepAnExpiredTranscriptOnDiskForever() {
        val reserve = File(app.filesDir, "history.expiry")
        reserve.writeBytes(ByteArray(4096) { 0x7f })
        try {
            val later = start.copy(wall = start.wall + 25 * hour, elapsed = start.elapsed + 25 * hour)
            assertTrue(HistoryStore.load(app, later).isEmpty())
            assertFalse(file.exists() && "synthetic-raw" in file.readText())
            assertFalse(reserve.exists())
        } finally {
            HistoryStore.clear(app)
        }
    }

    @Test fun tornFileCannotSurviveInLimitedHistory() {
        file.writeText("""[{"raw":"private-raw","cleaned":"part""")
        HistoryStore.reconcile(app)
        assertFalse(file.exists() && file.readText().contains("private-raw"))
    }

    @Test fun mixedCorruptAndGoodEntriesRetainOnlyTheGoodOne() {
        file.writeText("""[{"time":${start.wall},"raw":"valid","cleaned":"keep"},{"raw":"invalid","cleaned":"discard"}]""")
        assertEquals("keep", HistoryStore.load(app).single().cleaned)
        assertTrue(file.readText().contains("valid"))
        assertFalse(file.readText().contains("discard"))
    }

    // 保留期限寫不下來時，刻意讓偏好仍是舊值，不能靠當下程序的快取通過。
    private fun refusedPreferences() = object : ContextWrapper(app) {
        override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
            val real = super.getSharedPreferences(name, mode)
            if (name != "history") return real
            return object : SharedPreferences by real {
                override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor by real.edit() {
                    override fun putString(key: String?, value: String?): SharedPreferences.Editor = this
                    override fun commit() = false
                    override fun apply() = Unit
                }
            }
        }
    }

    @Test fun reviewRetentionWriteFailureIsVisible() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        assertEquals(HistoryStore.PRUNE_PENDING, HistoryStore.applyRetention(refusedPreferences(), HistoryRetention.DAY))
        assertEquals(HistoryRetention.DAY, HistoryRetentionSetting.setting(app))
    }

    @Test fun reviewDaySurvivesRefusedPreferenceWrite() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        HistoryStore.applyRetention(refusedPreferences(), HistoryRetention.DAY)
        val later = start.copy(wall = start.wall + 25 * hour, boot = start.boot + 1, elapsed = 5000)
        assertTrue(HistoryStore.load(app, later).isEmpty())
        assertFalse(file.exists() && file.readText().contains("synthetic-"))
        assertEquals(HistoryRetention.DAY, HistoryRetentionSetting.setting(app))
    }

    @Test fun reviewNoneSurvivesRefusedPreferenceWrite() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        HistoryStore.applyRetention(refusedPreferences(), HistoryRetention.NONE)
        HistoryStore.append(app, "demo-in", "demo-out")
        assertTrue(HistoryStore.load(app).isEmpty())
        assertFalse(file.exists() && file.readText().contains("demo-in"))
        assertEquals(HistoryRetention.NONE, HistoryRetentionSetting.setting(app))
    }

    /** 模擬從舊版接手，只有舊的設定和歷史檔，沒有新版本的預留檔。 */
    private fun oldFiles(block: (ContextWrapper, File) -> Unit) {
        val folder = kotlin.io.path.createTempDirectory(app.cacheDir.toPath(), "upgrade-history-").toFile()
        val isolated = object : ContextWrapper(app) {
            override fun getFilesDir() = folder
            override fun getNoBackupFilesDir() = File(folder, "local").apply { mkdirs() }
        }
        try {
            val old = HistoryStore.Record(start.wall - 25 * hour, "demo-expired", "demo-expired")
            val fresh = HistoryStore.Record(start.wall - hour, "demo-recent", "demo-recent")
            File(folder, "history.json").writeText(com.utuvo.type.core.HistoryCodec.encode(listOf(fresh, old).map {
                com.utuvo.type.core.HistoryCodec.Record(it.time, it.raw, it.cleaned, 0)
            }))
            block(isolated, folder)
        } finally {
            folder.deleteRecursively()
        }
    }

    @Test fun reviewLegacyHistoryReservesRetentionByteBeforeSpaceRunsOut() = oldFiles { c, dir ->
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        HistoryStore.reconcile(c)
        val marker = File(dir, "history.retention")
        assertTrue("不能等寫入失敗後才建立備用檔", marker.isFile && marker.length() == 1L)
        assertEquals(2, HistoryStore.load(c).size)
        assertEquals(HistoryRetention.FOREVER, HistoryRetentionSetting.setting(c))
    }

    @Test fun reviewTornRetentionByteStillRemovesAlreadyExpiredWords() = oldFiles { c, dir ->
        val marker = File(dir, "history.retention")
        marker.writeBytes(byteArrayOf(120))
        assertEquals(HistoryRetention.NONE, HistoryRetentionSetting.setting(c))
        assertTrue("設定不明時不能顯示或加寫", HistoryStore.load(c).isEmpty())
        assertNull(HistoryStore.permit(c))
        val raw = File(dir, "history.json").readText()
        assertFalse("上次已存妥的期限不能失效", "demo-expired" in raw)
        assertTrue("未逾期的原稿不能因為讀取失敗被刪掉", "demo-recent" in raw)
        marker.writeBytes(byteArrayOf(0))
        assertEquals("demo-recent", HistoryStore.load(c).single().raw)
    }

    @Test fun reviewForeverRepairsOversizedFileOnDisk() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        oversizedHistoryCannotKeepMoreThanTheDisclosedLimit()
    }
}
