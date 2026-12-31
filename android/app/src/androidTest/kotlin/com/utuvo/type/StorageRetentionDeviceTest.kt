package com.utuvo.type

import android.content.Intent
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.core.HistoryRetention
import java.io.File
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 直接核對私有檔，不能只過濾畫面。 */
@RunWith(AndroidJUnit4::class)
class StorageRetentionDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val history = File(app.filesDir, "history.json")
    private val settings = PrefsSnapshot(app, "history")
    private val saved = HistoryStore.load(app)
    private val now = System.currentTimeMillis()
    private val day = TimeUnit.DAYS.toMillis(1)
    private val expired = HistoryStore.Record(now - day - 3600000, "expired-input", "expired-output", 4)
    private val fresh = HistoryStore.Record(now - 1000, "fresh-input", "fresh-output", 3)

    @Before fun seed() {
        HistoryRetentionSetting.set(app, HistoryRetention.DAY)
        HistoryStore.restore(app, listOf(fresh, expired))
    }

    @After fun restore() {
        settings.restore()
        HistoryStore.restore(app, saved)
    }

    // 同時擋住舊版和目前版的暫存路徑，模擬無法配置新檔。只移除本測試建立的目錄。
    private fun withoutStaging(action: () -> Unit) {
        val owned = mutableListOf<File>()
        try {
            for (root in listOf(app.filesDir, app.noBackupFilesDir)) {
                val dir = File(root, "history.json.${Thread.currentThread().id}.tmp")
                check(dir.mkdir())
                owned.add(dir)
                check(File(dir, "block").createNewFile())
            }
            action()
        } finally {
            for (dir in owned) {
                File(dir, "block").delete()
                dir.delete()
            }
        }
    }

    @Test fun shorteningRetentionToDeleteEverythingDoesNotNeedStorage() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        HistoryStore.restore(app, listOf(expired))
        withoutStaging {
            assertEquals(1, HistoryStore.applyRetention(app, HistoryRetention.DAY))
            assertEquals(HistoryRetention.DAY, HistoryRetentionSetting.setting(app))
            assertFalse(history.exists() && history.readText().contains("expired-"))
        }
    }

    @Test fun shorterLimitHidesExpiredRecordsEvenWhenPruningMustWait() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        withoutStaging {
            val removed = HistoryStore.applyRetention(app, HistoryRetention.DAY)
            assertTrue("不能誤報刪除成功", removed <= 0)
            assertEquals(HistoryRetention.DAY, HistoryRetentionSetting.setting(app))
            assertEquals(listOf(fresh), HistoryStore.load(app))
            assertTrue(history.readText().contains("fresh-input"))
        }
        assertEquals(listOf(fresh), HistoryStore.load(app))
        assertFalse(history.readText().contains("expired-"))
    }

    @Test fun cannotExtendUntilAllExpiredEntriesAreGone() {
        withoutStaging {
            val removed = HistoryStore.applyRetention(app, HistoryRetention.FOREVER)
            assertTrue("不能誤報刪除成功", removed <= 0)
            assertEquals(HistoryRetention.DAY, HistoryRetentionSetting.setting(app))
            assertEquals(listOf(fresh), HistoryStore.load(app))
            assertTrue(history.readText().contains("fresh-input"))
        }
        HistoryStore.applyRetention(app, HistoryRetention.FOREVER)
        assertEquals(HistoryRetention.FOREVER, HistoryRetentionSetting.setting(app))
        assertEquals(listOf(fresh), HistoryStore.load(app))
        assertFalse(history.readText().contains("expired-"))
    }

    @Test fun deletingLastCurrentEntryNeedsNoStagingFile() {
        withoutStaging {
            HistoryStore.remove(app, fresh.time)
            assertTrue(HistoryStore.load(app).isEmpty())
            assertFalse(history.exists() && history.readText().contains("-input"))
        }
    }

    @Test fun failedSwipeLeavesOriginalIntactForRetry() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        withoutStaging {
            HistoryStore.remove(app, fresh.time)
            assertEquals(listOf(fresh, expired), HistoryStore.load(app))
        }
        HistoryStore.remove(app, fresh.time)
        assertEquals(listOf(expired), HistoryStore.load(app))
    }

    @Test fun loadingPrunesBothCopiesAndKeepsRecentRecord() {
        assertEquals(listOf(fresh), HistoryStore.load(app))
        assertFalse(history.readText().contains("expired-"))
        assertTrue(history.readText().contains("fresh-input"))
    }

    @Test fun fullyExpiredHistoryNeedsNoSpaceForAnotherFile() {
        HistoryStore.restore(app, listOf(expired))
        val blocked = object : android.content.ContextWrapper(app) {
            override fun getNoBackupFilesDir(): File = history
        }
        assertTrue(HistoryStore.load(blocked).isEmpty())
        assertFalse("過期資料要從檔案清除", history.exists() && history.readText().contains("expired-"))
    }

    @Test fun expiryHidesOldTextAndRetriesAfterTemporaryWriteFailure() {
        // 用普通檔案擋住暫存寫入，模擬儲存空間無法建立新檔。舊檔裡仍有要保留的資料。
        val blocked = object : android.content.ContextWrapper(app) {
            override fun getNoBackupFilesDir(): File = history
        }
        assertEquals(listOf(fresh), HistoryStore.load(blocked))
        assertTrue("重寫不成也不能把新紀錄丟掉", history.readText().contains("fresh-input"))
        assertEquals(listOf(fresh), HistoryStore.load(app))
        assertFalse("空間恢復後要補清舊原文", history.readText().contains("expired-"))
    }

    @Test fun writingPrunesEvenWithoutOpeningHistory() {
        HistoryStore.append(app, "third-input", "third-output")
        assertFalse(history.readText().contains("expired-"))
        assertEquals(listOf("third-output", fresh.cleaned), HistoryStore.load(app).map { it.cleaned })
    }

    @Test fun noneDoesNotResurrectOldTextAndForeverKeepsIt() {
        HistoryRetentionSetting.set(app, HistoryRetention.FOREVER)
        assertEquals(listOf(fresh, expired), HistoryStore.load(app))
        HistoryRetentionSetting.set(app, HistoryRetention.NONE)
        HistoryStore.append(app, "discard", "discard")
        assertTrue(HistoryStore.load(app).isEmpty())
        assertFalse(history.exists() && history.readText().contains("input"))
    }

    @Test fun choosingNoHistoryErasesUnreadableTranscript() {
        history.writeText("""[{"time":1,"raw":"interrupted-input","cleaned":"unfinished""")
        HistoryStore.applyRetention(app, HistoryRetention.NONE)
        assertFalse("選擇不保留後，仍留下寫到一半的原文", history.exists() && history.readText().contains("interrupted-input"))
    }

    @Test fun noHistoryPurgesAnUndecodableRecordEvenAfterReopening() {
        HistoryRetentionSetting.set(app, HistoryRetention.NONE)
        history.writeText("""[{"raw":"legacy-input","cleaned":"legacy-output"}]""")
        assertTrue(HistoryStore.load(app).isEmpty())
        assertFalse("不保留時不能只隱藏缺少時間的紀錄", history.exists() && history.readText().contains("legacy-"))
    }

    @Test fun changingToForeverDoesNotBringBackExpiredText() {
        HistoryStore.applyRetention(app, HistoryRetention.FOREVER)
        assertEquals(listOf(fresh), HistoryStore.load(app))
        assertFalse(history.readText().contains("expired-"))
    }

    @Test fun alarmDeliveryPrunesWithoutAnotherReadOrWrite() {
        val expiry = Intent().setClassName(app, "com.utuvo.type.HistoryExpiry")
        app.sendBroadcast(expiry)
        val deadline = SystemClock.elapsedRealtime() + 4000
        while (history.readText().contains("expired-") && SystemClock.elapsedRealtime() < deadline) Thread.sleep(50)
        assertFalse(history.readText().contains("expired-"))
        assertTrue(history.readText().contains("fresh-output"))
    }

    @Test fun compressedAudioIsNeverWrittenUnderAVisibleName() {
        val namedWrites = java.util.concurrent.atomic.AtomicInteger()
        val observer = object : android.os.FileObserver(app.cacheDir, android.os.FileObserver.MODIFY) {
            override fun onEvent(event: Int, path: String?) {
                if (path != null && path.startsWith("utuvo-cloud-asr-") && path.endsWith(".m4a")) {
                    namedWrites.incrementAndGet()
                }
            }
        }
        observer.startWatching()
        try {
            val encoded = CloudAudioEncoder.encode(FloatArray(48_000) { if (it % 40 < 20) 0.125f else -0.125f })
            assertTrue("應驗到實際壓縮", encoded.compressed)
            assertEquals("ftyp", String(encoded.bytes, 4, 4, Charsets.US_ASCII))
            Thread.sleep(150)
            assertEquals("壓縮期間出現有檔名的音訊", 0, namedWrites.get())
            assertTrue(app.cacheDir.listFiles().orEmpty().none { it.name.startsWith("utuvo-cloud-asr-") && it.extension == "m4a" })
        } finally {
            observer.stopWatching()
        }
    }

    @Test fun visibleHistoryExpiresWithoutAnotherTap() {
        val activity = launch()
        try {
            val remaining = 4_000L
            val nearExpiry = expired.copy(time = System.currentTimeMillis() - day + remaining)
            HistoryStore.restore(app, listOf(fresh, nearExpiry))
            inst.runOnMainSync { activity.viewByDescription("tab:1").performClick() }
            val device = androidx.test.uiautomator.UiDevice.getInstance(inst)
            val row = androidx.test.uiautomator.By.desc("history:expired-output")
            assertTrue(device.wait(androidx.test.uiautomator.Until.hasObject(row), 3000))
            assertTrue("期限過了仍顯示在畫面", device.wait(androidx.test.uiautomator.Until.gone(row), remaining + 3000))
            assertFalse(history.readText().contains("expired-"))
            assertTrue(history.readText().contains("fresh-input"))
        } finally {
            inst.runOnMainSync { activity.finish() }
        }
    }

    @Test fun reopeningPurgesInterruptedHistoryWritesButNotUnrelatedFiles() {
        val abandoned = File.createTempFile("history.json.", ".tmp", app.filesDir)
        val unrelated = File.createTempFile("history.json.other-", ".tmp", app.filesDir)
        try {
            abandoned.writeText("expired-input expired-output")
            val activity = launch()
            try {
                val end = SystemClock.elapsedRealtime() + 4000
                while (abandoned.exists() && SystemClock.elapsedRealtime() < end) Thread.sleep(50)
                assertFalse("上次寫入未完成的逐字稿還在", abandoned.exists())
                assertTrue(unrelated.exists())
                assertTrue(history.readText().contains("fresh-input"))
            } finally {
                inst.runOnMainSync { activity.finish() }
            }
        } finally {
            abandoned.delete()
            unrelated.delete()
        }
    }

    @Test fun reopeningPurgesOnlyOrphanedSpeechFiles() {
        val orphan = File.createTempFile("utuvo-cloud-asr-", ".m4a")
        val unrelated = File.createTempFile("another-feature-", ".m4a")
        val wrongType = File.createTempFile("utuvo-cloud-asr-", ".txt")
        try {
            val activity = launch()
            try {
                val end = SystemClock.elapsedRealtime() + 3000
                while (orphan.exists() && SystemClock.elapsedRealtime() < end) Thread.sleep(50)
                assertFalse("還留著上次的錄音暫存", orphan.exists())
                assertTrue(unrelated.exists())
                assertTrue(wrongType.exists())
            } finally {
                inst.runOnMainSync { activity.finish() }
            }
        } finally {
            orphan.delete()
            unrelated.delete()
            wrongType.delete()
        }
    }

    private fun launch() = inst.startActivitySync(Intent(app, MainActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
}
