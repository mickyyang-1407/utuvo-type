package com.utuvo.type

import android.content.Intent
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LargeTextNavigationTest {
    /** 已完成鍵盤設定，打開直式小手機的首頁就要能點試打，不需要摸索著捲動。 */
    @Test fun reviewReadyPracticeFieldHasAFullTapTarget() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val context = inst.targetContext
        val expected = InstrumentationRegistry.getArguments().getString("expectedLanguage")
        val activity = inst.startActivitySync(Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
        val bounds = android.graphics.Rect()
        try {
            inst.waitForIdleSync()
            var visible = false
            inst.runOnMainSync { visible = activity.viewByDescription("tryField").getGlobalVisibleRect(bounds) }
            val config = activity.resources.configuration
            val dp = activity.resources.displayMetrics.density
            val details = "${config.locales} ${config.screenWidthDp}×${config.screenHeightDp}dp " +
                "字級 ${config.fontScale}，試打框可見範圍 $bounds"
            if (expected != null) assertEquals(details, expected, config.locales[0].toLanguageTag())
            assertTrue(details, visible && bounds.width() >= 48 * dp && bounds.height() >= 48 * dp)
        } finally {
            inst.runOnMainSync { activity.finish() }
        }
    }

    @Test fun reviewNavigationAndProviderButtonsUseWholeWords() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val activity = inst.startActivitySync(Intent(inst.targetContext, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)) as MainActivity
        val issues = mutableListOf<String>()
        try {
            inst.runOnMainSync { activity.viewByDescription("tab:2").performClick() }
            inst.waitForIdleSync()
            inst.runOnMainSync {
                val labels = mutableSetOf<String>()
                val check = setOf(R.string.tab_settings, R.string.tab_history, R.string.tab_dictate, R.string.cloud_clear,
                    R.string.cloud_save, R.string.smart_test).map { activity.getString(it) }.toSet()
                fun visit(v: View) {
                    if (v.visibility != View.VISIBLE) return
                    if (v is ViewGroup) for (index in 0 until v.childCount) visit(v.getChildAt(index))
                    if (v !is Button || v.text.toString() !in check) return
                    labels.add(v.text.toString())
                    val layout = v.layout
                    if (layout == null || layout.lineCount != 1 || layout.getEllipsisCount(0) != 0 ||
                        layout.getLineWidth(0) > v.width - v.compoundPaddingLeft - v.compoundPaddingRight + 1f ||
                        layout.height > v.height - v.compoundPaddingTop - v.compoundPaddingBottom + 1)
                        issues += v.text.toString() + " " + v.width + "x" + v.height
                }
                visit(activity.window.decorView)
                issues.addAll(check.minus(labels).map { "沒有 $it" })
            }
        } finally { inst.runOnMainSync { activity.finish() } }
        assertEquals("分頁或設定按鈕有缺字、折行或裁切", emptyList<String>(), issues)
    }
}
