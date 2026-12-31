package com.utuvo.type

import android.content.Context
import android.content.ContextWrapper
import android.content.res.AssetManager
import android.os.Debug
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.utuvo.type.core.ZcFeatures
import com.utuvo.type.core.ZcScorer
import java.lang.reflect.InvocationTargetException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 注音AI選字壞掉時只能停用，鍵盤要繼續能打字。推論執行緒上沒接住的錯誤會讓整個鍵盤程序結束。 */
@RunWith(AndroidJUnit4::class)
class ZcRerankerFailureDeviceTest {
    private val app = InstrumentationRegistry.getInstrumentation().targetContext
    private val readings = listOf("ㄋㄧˇ", "ㄏㄠˇ")
    private val kbest = listOf("你好" to -1.0, "妳好" to -1.2)

    private fun state(name: String) = ZcReranker.javaClass.getDeclaredField(name).apply { isAccessible = true }
    private fun reset() {
        ZcReranker.release()
        ZcReranker.executor().submit {}.get(30, TimeUnit.SECONDS)
        state("disabled").setBoolean(null, false)
    }
    @Before fun before() = reset()
    @After fun after() = reset()

    /** 跟鍵盤一樣走背景執行緒。 */
    private fun rerank(context: Context, readings: List<String> = this.readings): String? {
        val done = CountDownLatch(1)
        var result: String? = "沒有回來"
        ZcReranker.rerankOnBackground(context, "", readings, kbest) { result = it; done.countDown() }
        assertTrue("推論沒有回來", done.await(60, TimeUnit.SECONDS))
        return result
    }

    private fun errors() = listOf(ExceptionInInitializerError("測試"), NoClassDefFoundError("測試"),
        UnsatisfiedLinkError("測試"), LinkageError("測試"), OutOfMemoryError("測試"))

    @Test fun loadErrorsOnlyTurnItOff() {
        for (error in errors()) {
            reset()
            val broken = object : ContextWrapper(app) { override fun getAssets(): AssetManager = throw error }
            assertNull("$error", rerank(broken))
            assertTrue("$error：要停用", state("disabled").getBoolean(null))
            assertNull("$error：停用後不能再試", rerank(app))
        }
        // 對照：重設後真的能用，上面不是一直都回null。
        reset()
        assertNotNull(ZcReranker.vocabOrNull(app))
    }

    @Test fun inferenceErrorsOnlyTurnItOff() {
        for (error in errors()) {
            reset()
            val broken = object : AbstractList<String>() {
                override val size: Int get() = throw error
                override fun get(index: Int): String = throw error
            }
            assertNull("$error", rerank(app, broken))
            assertTrue("$error：要停用", state("disabled").getBoolean(null))
            ZcReranker.executor().submit {}.get(30, TimeUnit.SECONDS)
            assertNull("$error：停用後模型要放掉", state("session").get(null))
        }
    }

    /** 張量建到一半失敗：前面建好的要關掉。重複很多次，原生記憶體不能一直長。 */
    @Test fun halfBuiltTensorsAreClosed() {
        assertNotNull(ZcReranker.vocabOrNull(app))
        val session = state("session").get(null)
        val scorer = Class.forName("com.utuvo.type.ZcReranker\$OnnxScorer").declaredConstructors.first()
            .apply { isAccessible = true }.newInstance(session) as ZcScorer
        val n = 8
        val long = LongArray(n)
        // 最後一個張量的形狀跟資料對不上，前面八個都已經建好。
        val bad = ZcFeatures(ids = long, bases = long, tones = long, types = long, positions = long,
            mask = BooleanArray(n * n), projPos = LongArray(2), targetNode = LongArray(4), targetIds = LongArray(3),
            candidateCount = 2, syllableCount = 2)
        fun round(times: Int) = repeat(times) {
            try { scorer.score(bad); fail("形狀不對要失敗") } catch (e: ai.onnxruntime.OrtException) { } catch (e: InvocationTargetException) { throw e }
        }
        fun heap(): Long { Runtime.getRuntime().gc(); System.runFinalization(); Thread.sleep(300); return Debug.getNativeHeapAllocatedSize() }
        round(500)
        val before = heap()
        round(20_000)
        val grown = heap() - before
        Log.i("UTUVOBackupOff", "張量建到一半失敗2萬次，原生記憶體多了${grown / 1024}KB")
        assertTrue("原生記憶體多了${grown / 1024}KB", grown < 4L * 1024 * 1024)
    }
}
