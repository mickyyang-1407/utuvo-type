package com.utuvo.type

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** 與AudioRecord共用錄音迴圈。第一批樣本正常，接著模擬麥克風被收回。 */
class RecorderInterruptionTest {
    private fun interrupted(fail: () -> Int) {
        val recorder = CloudRecorder()
        val reads = AtomicInteger()
        val error = CountDownLatch(1)
        recorder.startWithSource({ buffer, _ ->
            when (reads.incrementAndGet()) {
                1 -> { buffer.fill(4096); 1600 }
                2 -> { error.countDown(); fail() }
                else -> { Thread.sleep(5); -6 }
            }
        })
        try {
            assertTrue(error.await(2, TimeUnit.SECONDS))
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(1)
            while (recorder.isActive && reads.get() < 3 && System.nanoTime() < deadline) Thread.sleep(5)
            assertEquals("讀取失敗後不能空轉", 2, reads.get())
            assertFalse(recorder.isActive)
            assertFalse(recorder.limitReached)
            assertTrue("前段仍要能交給收尾流程", recorder.hasSamplesToClaim)
            val saved = recorder.stop()
            assertEquals(1600, saved.size)
            assertTrue(saved.all { it == 0.125f })
            assertFalse(recorder.hasSamplesToClaim)
        } finally {
            recorder.cancel()
        }
    }

    @Test fun deadObjectStopsAndPreservesEarlierAudio() = interrupted { -6 }

    @Test fun exceptionPreservesEarlierAudio() = interrupted { throw IllegalStateException() }

    @Test fun interruptedRecorderNotifiesOnceWithThePreservedSamplesReady() {
        val recorder = CloudRecorder()
        val finished = CountDownLatch(1)
        val notifications = AtomicInteger()
        var ready = false
        recorder.onInterrupted = {
            notifications.incrementAndGet()
            ready = !recorder.isActive && recorder.hasSamplesToClaim
            finished.countDown()
        }
        val reads = AtomicInteger()
        try {
            recorder.startWithSource({ _, count -> if (reads.incrementAndGet() == 1) count else -6 })
            assertTrue(finished.await(3, TimeUnit.SECONDS))
            assertTrue(ready)
            assertTrue(recorder.stop().isNotEmpty())
            assertEquals(1, notifications.get())
            assertEquals(2, reads.get())
        } finally {
            recorder.cancel()
        }
    }

    @Test fun cancellingWhileAReadFailsDoesNotResurrectAudio() {
        val recorder = CloudRecorder()
        val secondRead = CountDownLatch(1)
        var first = true
        recorder.startWithSource({ _, count ->
            if (first) { first = false; count }
            else { secondRead.countDown(); Thread.sleep(50); -6 }
        })
        assertTrue(secondRead.await(2, TimeUnit.SECONDS))
        recorder.cancel()
        assertTrue(recorder.stop().isEmpty())
        assertFalse(recorder.hasSamplesToClaim)
    }
}
