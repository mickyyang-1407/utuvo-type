package com.utuvo.type

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.SmartCleanup.Provider
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 由clean排隊，實際執行取消物件、429備援、400重試、寫入整份JSON及回呼。 */
@RunWith(AndroidJUnit4::class)
class QueuedCleanupDeviceTest {
    private val app = InstrumentationRegistry.getInstrumentation().targetContext
    private val prefs = listOf("smart", "secret").map { PrefsSnapshot(app, it) }
    private val net = RecordingNetwork()
    private val markers = List(6) { "field-fixture-$it" }
    private val context = SmartCleanup.CleanupContext(markers[0], markers[1], markers[2], markers[3], markers[4], markers[5])
    private val raw = "請確認下週的會議時間"

    @Before fun setup() {
        testConnection = net::connect
        Provider.entries.forEach { SecretStore.delete(app, it.secretField) }
        for (p in listOf(Provider.GROQ, Provider.GEMINI)) SecretStore.save(app, "fixture-" + p.id, p.secretField)
        SmartCleanup.setProvider(app, Provider.GROQ)
        SmartCleanup.setEnabled(app, true)
        SmartCleanup.setIncludeAppContext(app, true)
        SmartCleanup.setFallbackProvider(app, "auto")
        CloudASR.setEnabled(app, true)
    }

    @After fun restore() {
        prefs.forEach { it.restore() }
        testConnection = null
    }

    @Test fun noContextAnywhereInEitherBackupBody() {
        net.response = { when (net.writes.size) { 1 -> 429; 2 -> 400; else -> 200 } to raw }
        val done = CountDownLatch(1)
        val request = SmartCleanup.clean(app, raw, { done.countDown() }, context)
        assertTrue(done.await(8, TimeUnit.SECONDS))
        assertFalse(request.isCancelled)
        assertEquals(listOf("api.groq.com", "generativelanguage.googleapis.com", "generativelanguage.googleapis.com"),
            net.writes.map { it.host })
        assertTrue(net.writes.all { raw in it.body })
        for (marker in markers) {
            assertTrue(marker in net.writes.first().body)
            assertTrue(net.writes.drop(1).none { marker in it.body })
        }
    }

    @Test fun closingAndReopeningCloudAtTheWriteBoundaryCancelsQueuedCleanup() {
        net.beforeWrite = {
            CloudASR.setEnabled(app, false)
            CloudASR.setEnabled(app, true)
        }
        val done = CountDownLatch(1)
        SmartCleanup.clean(app, raw, { done.countDown() }, context)
        assertTrue(done.await(8, TimeUnit.SECONDS))
        assertEquals(0, net.writes.size)
    }

    @Test fun editingAddressAtTheWriteBoundaryCancelsQueuedCompletion() {
        SmartCleanup.setCustom(app, "https://first.invalid/chat", "first")
        SmartCleanup.setProvider(app, Provider.CUSTOM)
        SecretStore.save(app, "fixture", Provider.CUSTOM.secretField)
        net.beforeWrite = {
            SmartCleanup.setCustom(app, "https://second.invalid/chat", "second")
            SmartCleanup.setCustom(app, "https://first.invalid/chat", "first")
        }
        val done = CountDownLatch(1)
        SmartCleanup.completeAsync(app, "fixture", raw) { done.countDown() }
        assertTrue(done.await(8, TimeUnit.SECONDS))
        assertEquals(0, net.writes.size)
    }

    @Test fun queuedConnectionWarmUpIsAlsoRevokedWhenTheServiceChanges() {
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val drained = CountDownLatch(1)
        val connections = java.util.concurrent.CopyOnWriteArrayList<String>()
        val queues = SmartCleanup.privateField("workQueues") as CleanupWorkQueues
        testConnection = { url -> connections.add(url.host); net.connect(url) }
        try {
            queues.warmup {
                entered.countDown()
                check(release.await(10, TimeUnit.SECONDS))
            }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            SmartCleanup.warmUp(app)
            SmartCleanup.setProvider(app, Provider.GEMINI)
            SmartCleanup.warmUp(app)
            queues.warmup { drained.countDown() }
        } finally {
            release.countDown()
        }
        assertTrue(drained.await(5, TimeUnit.SECONDS))
        assertEquals(listOf("generativelanguage.googleapis.com"), connections)
    }
}
