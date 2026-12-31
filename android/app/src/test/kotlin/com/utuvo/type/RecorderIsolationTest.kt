package com.utuvo.type

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RecorderIsolationTest {
    @Test fun stoppingWhileNextReadIsStuckKeepsOnlyCompleteBatches() {
        val recorder = CloudRecorder()
        val blocked = CountDownLatch(1)
        val release = CountDownLatch(1)
        val reads = AtomicInteger()
        try {
            assertTrue(recorder.startWithSource({ buffer, count ->
                if (reads.incrementAndGet() == 1) {
                    buffer.fill(4096)
                    count
                } else {
                    blocked.countDown()
                    release.await(10, TimeUnit.SECONDS)
                    -6
                }
            }))
            assertTrue(blocked.await(3, TimeUnit.SECONDS))
            val recovered = recorder.stop()
            assertEquals("完整讀到的第一批樣本不應消失", 2048, recovered.size)
            assertTrue(recovered.all { it == 0.125f })
        } finally {
            release.countDown()
            recorder.cancel()
        }
    }

    @Test fun blockedReadThatOutlivesCancelCannotReachTheNextRecorderTap() {
        val recorder = CloudRecorder()
        val blocked = CountDownLatch(1)
        val releaseOld = CountDownLatch(1)
        val oldDone = CountDownLatch(1)
        val receiving = CountDownLatch(1)
        val releaseNew = CountDownLatch(1)
        val stale = CountDownLatch(1)
        val reads = AtomicInteger()
        try {
            assertTrue(recorder.startWithSource({ buffer, count ->
                if (reads.incrementAndGet() != 1) throw IllegalStateException()
                blocked.countDown()
                check(releaseOld.await(12, TimeUnit.SECONDS))
                buffer.fill(100)
                oldDone.countDown()
                count
            }))
            assertTrue(blocked.await(3, TimeUnit.SECONDS))
            // 模擬系統收回麥克風，舊read在停止等候上限後才回來。
            recorder.cancel()
            recorder.pcmTap = { buffer, _ -> if (buffer[0].toInt() == 100) stale.countDown() }
            assertTrue(recorder.startWithSource({ buffer, count ->
                buffer.fill(200)
                receiving.countDown()
                releaseNew.await(6, TimeUnit.SECONDS)
                count
            }))
            assertTrue(receiving.await(3, TimeUnit.SECONDS))
            releaseOld.countDown()
            assertTrue(oldDone.await(3, TimeUnit.SECONDS))
            assertFalse("先前的錄音出現在下一次的系統辨識輸入", stale.await(500, TimeUnit.MILLISECONDS))
            assertEquals(1, reads.get())
            assertTrue(recorder.isActive)
        } finally {
            releaseOld.countDown()
            releaseNew.countDown()
            recorder.cancel()
        }
    }

    @Test fun cancellingDuringAMeterCallbackKeepsTheNextAudioPipeClean() {
        val recorder = CloudRecorder()
        val metering = CountDownLatch(1)
        val release = CountDownLatch(1)
        val receiving = CountDownLatch(1)
        val releaseNew = CountDownLatch(1)
        val stale = AtomicInteger()
        lateinit var oldReader: Thread
        try {
            recorder.onEnergy = {
                oldReader = Thread.currentThread()
                metering.countDown()
                check(release.await(12, TimeUnit.SECONDS))
            }
            assertTrue(recorder.startWithSource({ buffer, count ->
                buffer.fill(111)
                count
            }))
            assertTrue(metering.await(3, TimeUnit.SECONDS))
            recorder.cancel()
            recorder.onEnergy = null
            recorder.pcmTap = { buffer, _ -> if (buffer[0].toInt() == 111) stale.incrementAndGet() }
            assertTrue(recorder.startWithSource({ _, count ->
                receiving.countDown()
                releaseNew.await(6, TimeUnit.SECONDS)
                count
            }))
            assertTrue(receiving.await(3, TimeUnit.SECONDS))
            release.countDown()
            oldReader.join(3000)
            assertFalse(oldReader.isAlive)
            assertEquals("上一段音量更新晚到，不能把舊聲音送入新一段", 0, stale.get())
            assertTrue(recorder.isActive)
        } finally {
            release.countDown()
            releaseNew.countDown()
            recorder.cancel()
        }
    }
}
