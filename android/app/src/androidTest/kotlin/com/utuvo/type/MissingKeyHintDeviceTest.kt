package com.utuvo.type

import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.os.LocaleList
import android.view.Gravity
import android.view.View
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.lang.reflect.Proxy
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 缺金鑰的那一句帶著「去哪裡處理」，在鍵盤的提示列和失敗卡片上都要整句看得到。
 * 三種語言、每一家服務；窄手機、摺疊機外螢幕、一般手機；一般字級和最大字級。
 */
@RunWith(AndroidJUnit4::class)
class MissingKeyHintDeviceTest {
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val app = inst.targetContext
    private val texts = listOf(R.string.assistant_custom_incomplete, R.string.assistant_custom_no_endpoint, R.string.assistant_custom_no_model)

    private fun View.field(name: String): Any? = javaClass.getDeclaredField(name).apply { isAccessible = true }.get(this)

    /** 放不下就回傳量到的數字；照畫面真的畫到的筆畫算，不只看有沒有省略號。 */
    private fun cut(t: TextView): String? {
        val lines = t.layout ?: return "沒有排版"
        val last = lines.lineCount - 1
        val ink = Rect().also { t.paint.getTextBounds(t.text.toString(), lines.getLineStart(last), lines.getLineEnd(last), it) }
        val top = if (t.gravity and Gravity.VERTICAL_GRAVITY_MASK == Gravity.CENTER_VERTICAL) maxOf(0, (t.height - lines.height) / 2) else 0
        val bottom = top + lines.getLineBaseline(last) + ink.bottom
        val widest = (0..last).maxOf { lines.getLineMax(it) }
        val whole = lines.getLineEnd(last) == t.text.length && (0..last).none { lines.getEllipsisCount(it) > 0 }
        return if (whole && bottom <= t.height && widest <= t.width + 1) null else "${widest.toInt()}×$bottom，只有${t.width}×${t.height}"
    }

    @Test fun wholeSentenceIsVisibleEverywhere() {
        val bad = mutableListOf<String>()
        val out = File(app.getExternalFilesDir(null), "missing-key").apply { deleteRecursively(); mkdirs() }
        inst.runOnMainSync {
            for (tag in listOf("zh-TW", "zh-CN", "en")) for ((screen, wide) in listOf("窄手機" to 320, "摺疊機外螢幕" to 344, "一般手機" to 411)) for (scale in listOf(1f, 2f)) {
                val c = app.createConfigurationContext(Configuration(app.resources.configuration).apply {
                    setLocales(LocaleList(Locale.forLanguageTag(tag))); fontScale = scale; screenWidthDp = wide
                })
                val listener = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(KeyboardView.Listener::class.java)) { _, m, _ ->
                    if (m.returnType == Boolean::class.javaPrimitiveType) false else null
                } as KeyboardView.Listener
                val board = KeyboardView(c, listener)
                fun layout() {
                    val px = (wide * c.resources.displayMetrics.density).toInt()
                    repeat(2) {
                        board.measure(View.MeasureSpec.makeMeasureSpec(px, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
                        board.layout(0, 0, board.measuredWidth, board.measuredHeight)
                    }
                }
                val names = SmartCleanup.Provider.entries.associateWith { SmartCleanup.shortName(c, it) }
                val all = names.map { (p, n) -> p.name to c.getString(R.string.hint_missing_provider_key, n) } +
                    texts.mapIndexed { i, id -> "CUSTOM$i" to c.getString(id, names.getValue(SmartCleanup.Provider.CUSTOM)) }
                for ((id, text) in all) for (card in listOf(false, true)) {
                    if (card) board.showAnswerCard("講過的話", text) else board.setHint(text, error = true)
                    layout()
                    val view = board.field(if (card) "answerNote" else "hint") as TextView
                    val where = "$tag $screen${wide}dp 字級$scale ${if (card) "卡片" else "提示列"}"
                    cut(view)?.let { bad += "$where「$text」要$it" }
                    if (id == "CLAUDE" || id == "DASHSCOPE" || id == "CUSTOM0") {
                        val b = Bitmap.createBitmap(board.width, board.height, Bitmap.Config.ARGB_8888)
                        board.draw(Canvas(b))
                        File(out, "$tag-$wide-$scale-${if (card) "card" else "hint"}-$id.png").outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 90, it) }
                        b.recycle()
                    }
                    if (card) board.hideAnswerCard()
                }
            }
        }
        assertEquals("", bad.joinToString("\n"))
    }

    @Test fun reviewLanguageBadgeInkFitsAtDoubleSize() {
        val problems = mutableListOf<String>()
        inst.runOnMainSync {
            for (tag in listOf("zh-TW", "zh-CN", "en")) for (width in listOf(320, 344, 411, 802)) {
                val c = app.createConfigurationContext(Configuration(app.resources.configuration).apply {
                    setLocales(LocaleList(Locale.forLanguageTag(tag))); fontScale = 2f; screenWidthDp = width
                })
                val listener = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(KeyboardView.Listener::class.java)) { _, m, _ ->
                    if (m.returnType == Boolean::class.javaPrimitiveType) false else null
                } as KeyboardView.Listener
                val board = KeyboardView(c, listener)
                val badge = board.field("langBadge") as TextView
                val method = board.javaClass.getDeclaredMethod("setLanguageBadge", DictationLanguage::class.java).apply { isAccessible = true }
                val px = (width * c.resources.displayMetrics.density).toInt()
                for (language in DictationLanguage.entries) {
                    method.invoke(board, language)
                    repeat(2) {
                        board.measure(View.MeasureSpec.makeMeasureSpec(px, View.MeasureSpec.EXACTLY),
                            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
                        board.layout(0, 0, px, board.measuredHeight)
                    }
                    cut(badge)?.let { problems += "$tag $width " + badge.text + " $it" }
                    if (badge.textSize < 13 * c.resources.displayMetrics.density) problems += "$tag $width " + badge.text + " 過小"
                }
            }
        }
        assertEquals(emptyList<String>(), problems)
    }
}
