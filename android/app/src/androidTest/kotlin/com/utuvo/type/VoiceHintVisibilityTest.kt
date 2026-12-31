package com.utuvo.type

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.os.SystemClock
import android.util.Log
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.Locale
import kotlin.math.roundToInt

/**
 * F1：錄音時鍵盤上的提示（特別是「音訊會送到哪一家」）在 3 種介面語言 × 3 種字級 × 3 種寬度下都不得裁切或蓋住按鈕。
 */
@RunWith(AndroidJUnit4::class)
class VoiceHintVisibilityTest {

    private class StubListener : KeyboardView.Listener {
        override fun onOrbTap() {}
        override fun onTranslatePick(target: Translation.Target) {}
        override fun onTranslateArm() {}
        override fun onTranslateCancel() {}
        override fun onSurfaceChanged(surface: KeyboardView.Surface) {}
        override fun onCompose(key: Char) {}
        override fun onInsert(text: String) {}
        override fun onDelete() {}
        override fun onSpace() {}
        override fun onEnter() {}
        override fun onPickCandidate(index: Int) {}
        override fun onDictationLanguage(language: DictationLanguage) {}
        override fun onToggleCandidatePanel() {}
        override fun onToggleHantInput() {}
        override fun onSwitchKeyboard() {}
        override fun onUndoInsert(text: String) {}
        override fun onUndoCompose() {}
        override fun onUndoDelete() {}
        override fun onUndoSpace() {}
    }

    private data class HintCase(
        val id: String,
        val text: String,
        val requiredDestination: String?
    )

    private fun configuredContext(languageTag: String, fontScale: Float, widthDp: Int): Context {
        val base = InstrumentationRegistry.getInstrumentation().targetContext
        val locale = Locale.forLanguageTag(languageTag)
        val cfg = Configuration(base.resources.configuration).apply {
            setLocale(locale)
            setLayoutDirection(locale)
            this.fontScale = fontScale
            this.smallestScreenWidthDp = widthDp
            this.screenWidthDp = widthDp
        }
        return base.createConfigurationContext(cfg)
    }

    private fun buildCases(ctx: Context): List<HintCase> {
        val speechServices = listOf("Google", ctx.getString(R.string.hint_system_speech))
        val blockedReasons = listOf(
            "cannotHear:Claude" to ctx.getString(R.string.hint_cloud_blocked_speech, "Claude"),
            "cannotHear:Custom" to ctx.getString(R.string.hint_cloud_blocked_speech, ctx.getString(R.string.smart_service_custom)),
            "noKey:Gemini" to ctx.getString(R.string.hint_cloud_blocked_key, "Gemini"),
            "noKey:Groq" to ctx.getString(R.string.hint_cloud_blocked_key, "Groq"),
            "noKey:OpenAI" to ctx.getString(R.string.hint_cloud_blocked_key, "OpenAI"),
            "noKey:Bailian" to ctx.getString(R.string.hint_cloud_blocked_key, ctx.getString(R.string.smart_service_dashscope)),
            "noBackup" to ctx.getString(R.string.hint_cloud_blocked_backup)
        )
        val cloudBadge = ctx.getString(R.string.assistant_badge_cloud)
        val engineLabels = listOf(
            "none" to ctx.getString(R.string.assistant_badge_none),
            "cloud" to cloudBadge,
            "gemini" to "$cloudBadge・${ctx.getString(R.string.smart_provider_gemini)}",
            "groq" to "$cloudBadge・${ctx.getString(R.string.smart_provider_groq)}",
            "openai" to "$cloudBadge・${ctx.getString(R.string.smart_provider_openai)}",
            "dashscope" to "$cloudBadge・${ctx.getString(R.string.smart_provider_dashscope)}",
            "custom" to "$cloudBadge・${ctx.getString(R.string.smart_provider_custom)}"
        )

        val cases = ArrayList<HintCase>()
        cases += HintCase("dictate:onDevice", ctx.getString(R.string.hint_listening_device), null)
        for (speech in speechServices) {
            cases += HintCase("dictate:cloud:$speech", ctx.getString(R.string.hint_listening_cloud, speech), speech)
        }
        for ((reasonId, why) in blockedReasons) {
            cases += HintCase("blocked:onDevice:$reasonId", ctx.getString(R.string.hint_cloud_blocked_device, why), null)
            for (speech in speechServices) {
                cases += HintCase("blocked:system:$reasonId:$speech", ctx.getString(R.string.hint_cloud_blocked_system, why, speech), speech)
            }
        }
        for ((engineId, engine) in engineLabels) {
            val base = ctx.getString(R.string.hint_editing_engine, engine)
            cases += HintCase("edit:$engineId:onDevice", base, null)
            for (speech in speechServices) {
                cases += HintCase("edit:$engineId:cloud:$speech", ctx.getString(R.string.hint_audio_to, base, speech), speech)
            }
        }
        // 真的會送到使用者選的那家：每一家、有沒有備援、系統那邊連不連網。
        val hearing = SmartCleanup.Provider.entries.filter(CloudASR::supports)
        for (speech in speechServices) {
            val hint = RecordingHint({ id, args -> ctx.getString(id, *args) }, { speech })
            for (cloud in hearing) for (backup in hearing.filter { it != cloud } + null) for (onDevice in listOf(true, false)) {
                val route = RecordingRoute.of(onDevice, cloud, listOfNotNull(backup))
                cases += HintCase("sent:${cloud.id}:${backup?.id}:${if (onDevice) "onDevice" else speech}",
                    hint.dictating(route, null, null), hint.serviceName(backup ?: cloud))
            }
        }
        for (target in Translation.all) {
            val targetName = ctx.getString(target.labelRes)
            val ready = ctx.getString(R.string.hint_listening_translate, targetName)
            val download = ctx.getString(R.string.hint_translate_download, targetName)
            cases += HintCase("translate:${target.code}:ready:onDevice", ready, null)
            cases += HintCase("translate:${target.code}:download:onDevice", download, null)
            for (speech in speechServices) {
                cases += HintCase("translate:${target.code}:ready:cloud:$speech", ctx.getString(R.string.hint_audio_to, ready, speech), speech)
                cases += HintCase("translate:${target.code}:download:cloud:$speech", ctx.getString(R.string.hint_audio_to, download, speech), speech)
            }
        }
        return cases
    }

    private fun measureAndLayout(parent: FrameLayout, widthPx: Int, maxHeightPx: Int) {
        parent.measure(
            View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(maxHeightPx, View.MeasureSpec.AT_MOST)
        )
        parent.layout(0, 0, parent.measuredWidth, parent.measuredHeight)
    }

    private fun measureAndLayoutForDraw(parent: FrameLayout, widthPx: Int, maxHeightPx: Int) {
        measureAndLayout(parent, widthPx, maxHeightPx)
        // Auto-sizing side keys clear mLayout on the first layout pass and expect a second pass before drawing.
        measureAndLayout(parent, widthPx, maxHeightPx)
    }

    private fun boundsIn(ancestor: ViewGroup, target: View): Rect {
        val r = Rect()
        target.getDrawingRect(r)
        ancestor.offsetDescendantRectToMyCoords(target, r)
        return r
    }

    private fun findByText(root: View, text: String): TextView? {
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                findByText(root.getChildAt(i), text)?.let { return it }
            }
        }
        if (root is TextView && root.text?.toString() == text) return root
        return null
    }

    private fun findByDesc(root: View, desc: String): View? {
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                findByDesc(root.getChildAt(i), desc)?.let { return it }
            }
        }
        if (root.contentDescription?.toString() == desc) return root
        return null
    }

    private fun collectArcDots(voice: ViewGroup, ctx: Context): List<View> {
        val addDesc = ctx.getString(R.string.translate_add_language)
        val prefix = ctx.getString(R.string.translate_to, "__MARK__").substringBefore("__MARK__")
        val out = ArrayList<View>()
        for (i in 0 until voice.childCount) {
            val child = voice.getChildAt(i)
            val d = child.contentDescription?.toString().orEmpty()
            if (d == addDesc || (prefix.isNotEmpty() && d.startsWith(prefix))) out += child
        }
        return out
    }

    private fun collectSideKeyContainers(voice: ViewGroup): List<View> {
        val out = ArrayList<View>()
        for (i in 0 until voice.childCount) {
            val c = voice.getChildAt(i)
            if (c is android.widget.LinearLayout && c.orientation == android.widget.LinearLayout.VERTICAL) {
                out += c
            }
        }
        return out
    }

    @Test
    fun cloudBlockedStringsMatchServiceRouting() {
        val base = InstrumentationRegistry.getInstrumentation().targetContext
        val smart = PrefsSnapshot(base, "smart")
        val secret = PrefsSnapshot(base, "secret")
        try {
            for (p in SmartCleanup.Provider.entries) SecretStore.delete(base, p.secretField)
            CloudASR.setEnabled(base, true)
            SmartCleanup.setProvider(base, SmartCleanup.Provider.CUSTOM)
            SmartCleanup.setFallbackProvider(base, "off")
            assertEquals(CloudASR.Blocked.CANNOT_HEAR, CloudASR.blocked(base))
            assertEquals(base.getString(R.string.smart_service_custom), CloudASR.chosenServiceName(base))

            SmartCleanup.setProvider(base, SmartCleanup.Provider.GEMINI)
            assertEquals(CloudASR.Blocked.NO_KEY, CloudASR.blocked(base))
            assertEquals("Gemini", CloudASR.chosenServiceName(base))

            SmartCleanup.setFallbackProvider(base, "auto")
            assertEquals(CloudASR.Blocked.NO_BACKUP_KEY, CloudASR.blocked(base))
        } finally {
            smart.restore()
            secret.restore()
        }
    }

    @Test
    fun everyListeningHintFitsWithoutClippingOrOverlapAcrossLocalesScalesAndWidths() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val locales = listOf("zh-TW", "zh-CN", "en")
        val fontScales = listOf(1.0f, 1.3f, 2.0f)
        val widthsDp = listOf(320, 360, 412)
        val failures = ArrayList<String>()
        var totalChecks = 0

        inst.runOnMainSync {
            for (lang in locales) {
                var textSizeAt100 = 0f
                for (scale in fontScales) {
                    for (widthDp in widthsDp) {
                        val ctx = configuredContext(lang, scale, widthDp)
                        val density = ctx.resources.displayMetrics.density
                        val widthPx = (widthDp * density).roundToInt()
                        val maxHeightPx = (568 * density).roundToInt()
                        val parent = FrameLayout(ctx)
                        val kb = KeyboardView(ctx, StubListener())
                        kb.setEnterLabel(ctx.getString(R.string.key_return))
                        parent.addView(
                            kb,
                            FrameLayout.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.WRAP_CONTENT
                            )
                        )
                        kb.show(KeyboardView.Surface.VOICE, false)
                        measureAndLayout(parent, widthPx, maxHeightPx)

                        val voice = kb.getChildAt(0) as ViewGroup
                        val hintView = requireNotNull(findByText(voice, ctx.getString(R.string.hint_idle))) {
                            "找不到 hint view ($lang)"
                        }
                        if (scale == 1.0f) textSizeAt100 = hintView.textSize
                        if (scale == 2.0f) {
                            assertTrue(
                                "fontScale=2.0 必須放大 hint 字級：${hintView.textSize} vs $textSizeAt100",
                                hintView.textSize > textSizeAt100 * 1.4f
                            )
                        }

                        val orbView = requireNotNull(findByDesc(voice, ctx.getString(R.string.orb)))
                        val cancelView = requireNotNull(findByDesc(voice, ctx.getString(R.string.key_cancel_voice)))
                        val sideContainers = collectSideKeyContainers(voice)

                        // 長按花朵一次讓翻譯弧點量過位置，再取消回到一般狀態記錄位置。
                        orbView.performLongClick()
                        measureAndLayout(parent, widthPx, maxHeightPx)
                        val arcDots = collectArcDots(voice, ctx)
                        val arcBounds = arcDots.map { boundsIn(voice, it) }
                        val t = SystemClock.uptimeMillis()
                        orbView.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_CANCEL, 0f, 0f, 0))

                        kb.setListening(true)
                        kb.setCancelVisible(true)

                        val cases = buildCases(ctx)
                        for (c in cases) {
                            totalChecks++
                            kb.setHint(c.text, error = false)
                            measureAndLayout(parent, widthPx, maxHeightPx)

                            val layout = hintView.layout
                            val reason = StringBuilder()
                            if (hintView.visibility != View.VISIBLE || hintView.width <= 0 || hintView.height <= 0) {
                                reason.append("invisible(${hintView.width}x${hintView.height}); ")
                            }
                            if (layout == null) {
                                reason.append("null layout; ")
                            } else {
                                val lines = layout.lineCount
                                if (lines > hintView.maxLines) {
                                    reason.append("lines=$lines>maxLines=${hintView.maxLines}; ")
                                }
                                for (i in 0 until lines) {
                                    if (layout.getEllipsisCount(i) > 0) {
                                        reason.append("ellipsized(line=$i); ")
                                        break
                                    }
                                }
                                val availH = hintView.height - hintView.compoundPaddingTop - hintView.compoundPaddingBottom
                                val availW = hintView.width - hintView.compoundPaddingLeft - hintView.compoundPaddingRight
                                if (layout.height > availH || layout.getLineBottom(lines - 1) > availH) {
                                    reason.append("verticalClip(layoutH=${layout.height}>availH=$availH); ")
                                }
                                for (i in 0 until lines) {
                                    val lw = layout.getLineRight(i) - layout.getLineLeft(i)
                                    if (lw > availW + 1f) {
                                        reason.append("horizontalClip(line$i=$lw>availW=$availW); ")
                                        break
                                    }
                                }
                                if (layout.getLineStart(0) != 0 || layout.getLineEnd(lines - 1) != c.text.length) {
                                    reason.append("rangeClip(${layout.getLineStart(0)}..${layout.getLineEnd(lines - 1)}!=${c.text.length}); ")
                                }
                                val visibleEndLine = (0 until lines).lastOrNull { layout.getLineBottom(it) <= availH && it < hintView.maxLines }
                                val visibleText = if (visibleEndLine == null) "" else c.text.substring(0, layout.getLineEnd(visibleEndLine))
                                if (c.requiredDestination != null && !visibleText.contains(c.requiredDestination)) {
                                    reason.append("missingDest(${c.requiredDestination}) in visible='$visibleText'; ")
                                }
                            }

                            val hintBounds = boundsIn(voice, hintView)
                            val voiceBounds = boundsIn(kb, voice)
                            if (hintBounds.left < 0 || hintBounds.right > voice.width ||
                                hintBounds.top < 0 || hintBounds.bottom > voice.height ||
                                voiceBounds.bottom > kb.height
                            ) {
                                reason.append("outOfBounds(hint=$hintBounds,voice=${voice.width}x${voice.height},kbH=${kb.height}); ")
                            }
                            val orbBounds = boundsIn(voice, orbView)
                            if (Rect.intersects(hintBounds, orbBounds)) {
                                reason.append("overlapsOrb($hintBounds vs $orbBounds); ")
                            }
                            if (cancelView.visibility != View.VISIBLE) {
                                reason.append("cancelHidden; ")
                            } else {
                                val cancelBounds = boundsIn(voice, cancelView)
                                if (Rect.intersects(hintBounds, cancelBounds)) {
                                    reason.append("overlapsCancel($hintBounds vs $cancelBounds); ")
                                }
                            }
                            for (side in sideContainers) {
                                val sb = boundsIn(voice, side)
                                if (Rect.intersects(hintBounds, sb)) {
                                    reason.append("overlapsSideKeys($hintBounds vs $sb); ")
                                }
                            }
                            for ((idx, ab) in arcBounds.withIndex()) {
                                if (Rect.intersects(hintBounds, ab)) {
                                    reason.append("overlapsArc$idx($hintBounds vs $ab); ")
                                }
                            }

                            if (reason.isNotEmpty()) {
                                failures += "[$lang scale=$scale w=${widthDp}dp ${c.id}] $reason text='${c.text}'"
                            }
                        }
                    }
                }
            }
        }

        val summary = "VoiceHintMatrix totalChecks=$totalChecks failures=${failures.size}"
        Log.i("VoiceHintVisibilityTest", summary)
        if (failures.isNotEmpty()) {
            Log.e("VoiceHintVisibilityTest", failures.take(15).joinToString("\n"))
        }
        assertTrue(
            "$summary\n" + failures.take(20).joinToString("\n"),
            failures.isEmpty()
        )
    }

    @Test
    fun generalNonDestinationKeyboardMatchesCompactGeometryAndLogsHashes() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val hashes = ArrayList<String>()
        inst.runOnMainSync {
            for (lang in listOf("zh-TW", "en")) {
                val ctx = configuredContext(lang, 1.0f, 360)
                val density = ctx.resources.displayMetrics.density
                val widthPx = (360 * density).roundToInt()
                val parent = FrameLayout(ctx)
                val kb = KeyboardView(ctx, StubListener())
                kb.setEnterLabel(ctx.getString(R.string.key_return))
                parent.addView(kb, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

                val voice = kb.getChildAt(0) as ViewGroup
                val hintView = requireNotNull(findByText(voice, ctx.getString(R.string.hint_idle)))

                for ((name, hintRes) in listOf(
                    "idle" to R.string.hint_idle,
                    "editIdle" to R.string.hint_edit_idle,
                    "helpIdle" to R.string.hint_help_write_idle,
                    "askIdle" to R.string.hint_ask_idle,
                    "finishing" to R.string.hint_finishing
                )) {
                    kb.show(KeyboardView.Surface.VOICE, false)
                    kb.setListening(false)
                    kb.setHint(ctx.getString(hintRes), error = false)
                    measureAndLayoutForDraw(parent, widthPx, (640 * density).roundToInt())
                    assertEquals((232 * density).toInt(), voice.height)
                    assertEquals((200 * density).toInt(), hintView.width)
                    assertEquals(1, hintView.maxLines)
                    hashes += "$lang/$name=${bitmapSha256(kb)}"
                }
                for (surface in listOf(KeyboardView.Surface.EN, KeyboardView.Surface.HANT, KeyboardView.Surface.HANS)) {
                    kb.show(surface, false)
                    measureAndLayoutForDraw(parent, widthPx, (640 * density).roundToInt())
                    hashes += "$lang/$surface=${bitmapSha256(kb)}"
                }
            }
        }
        Log.i("VoiceHintVisibilityTest", "GENERAL_HASHES ${hashes.joinToString(" ")}")
    }

    /** 橫著拿的手機（可用高度 292–411dp）：錄音時鍵盤不准變高，整句都在，字不小於 100% 時的大小；停了要恢復。 */
    @Test
    fun onShortScreensTheKeyboardKeepsItsHeightAndTheHintStaysReadable() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val failures = ArrayList<String>()
        var checks = 0
        inst.runOnMainSync {
            for (lang in listOf("zh-TW", "zh-CN", "en")) for (scale in listOf(1.0f, 1.3f, 2.0f)) for ((w, h) in listOf(569 to 292, 640 to 360, 914 to 411)) {
                val base = configuredContext(lang, scale, w)
                val ctx = base.createConfigurationContext(Configuration(base.resources.configuration).apply { screenHeightDp = h })
                val density = ctx.resources.displayMetrics.density
                val parent = FrameLayout(ctx)
                val kb = KeyboardView(ctx, StubListener())
                kb.setEnterLabel(ctx.getString(R.string.key_return))
                parent.addView(kb, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
                kb.show(KeyboardView.Surface.VOICE, false)
                fun lay() = measureAndLayoutForDraw(parent, (w * density).roundToInt(), (600 * density).roundToInt())
                lay()
                val hintView = requireNotNull(findByText(kb.getChildAt(0), ctx.getString(R.string.hint_idle)))
                val voice = kb.getChildAt(0) as ViewGroup
                val idleHeight = kb.height; val idleSize = hintView.textSize
                kb.setListening(true); kb.setCancelVisible(true)
                for (c in buildCases(ctx)) {
                    checks++
                    kb.setHint(c.text, error = false); lay()
                    val layout = hintView.layout
                    val room = hintView.height - hintView.compoundPaddingTop - hintView.compoundPaddingBottom
                    val at = "$lang ${scale}x ${w}x$h ${c.id}"
                    if (kb.height != idleHeight) failures += "$at 鍵盤變高 $idleHeight→${kb.height}"
                    if (layout.height > room || layout.getLineEnd(layout.lineCount - 1) != c.text.length) failures += "$at 字放不下 ${layout.height}>$room"
                    if (hintView.textSize < 13 * density - 0.5f) failures += "$at 字太小 ${hintView.textSize / density}dp"
                    if (boundsIn(voice, hintView).bottom > voice.height) failures += "$at 超出語音區"
                    if (hintView.textSize > idleSize + 1f) failures += "$at 字比平常大 ${hintView.textSize}>$idleSize"
                }
                kb.setListening(false); kb.setCancelVisible(false); kb.setHint(ctx.getString(R.string.hint_idle), error = false); lay()
                if (kb.height != idleHeight || hintView.textSize != idleSize || hintView.width != (200 * density).toInt()) failures += "$lang ${scale}x ${w}x$h 停了沒恢復"
            }
        }
        Log.i("VoiceHintVisibilityTest", "SHORT_SCREEN checks=$checks failures=${failures.size}")
        assertTrue("${failures.size}/$checks\n" + failures.take(12).joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun renderScreenshotsAt320dp200Percent() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val app = inst.targetContext
        val outDir = File(app.getExternalFilesDir(null), "f1_screenshots").apply { mkdirs() }
        val rendered = ArrayList<String>()

        inst.runOnMainSync {
            val targets = listOf(
                "zh-TW" to { ctx: Context ->
                    val speech = ctx.getString(R.string.hint_system_speech)
                    val engine = "${ctx.getString(R.string.assistant_badge_cloud)}・${ctx.getString(R.string.smart_provider_dashscope)}"
                    ctx.getString(R.string.hint_audio_to, ctx.getString(R.string.hint_editing_engine, engine), speech)
                },
                "en" to { ctx: Context ->
                    val speech = ctx.getString(R.string.hint_system_speech)
                    val engine = "${ctx.getString(R.string.assistant_badge_cloud)}・${ctx.getString(R.string.smart_provider_dashscope)}"
                    ctx.getString(R.string.hint_audio_to, ctx.getString(R.string.hint_editing_engine, engine), speech)
                }
            )
            for ((lang, buildText) in targets) {
                val ctx = configuredContext(lang, 2.0f, 320)
                val density = ctx.resources.displayMetrics.density
                val widthPx = (320 * density).roundToInt()
                val parent = FrameLayout(ctx)
                val kb = KeyboardView(ctx, StubListener())
                kb.setEnterLabel(ctx.getString(R.string.key_return))
                parent.addView(kb, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
                kb.show(KeyboardView.Surface.VOICE, false)
                kb.setListening(true)
                kb.setCancelVisible(true)
                val text = buildText(ctx)
                kb.setHint(text, error = false)
                measureAndLayoutForDraw(parent, widthPx, (640 * density).roundToInt())

                val bmp = Bitmap.createBitmap(kb.width, kb.height, Bitmap.Config.ARGB_8888)
                kb.draw(Canvas(bmp))
                val file = File(outDir, "${lang}_320dp_200pct.png")
                FileOutputStream(file).use { out ->
                    assertTrue(bmp.compress(Bitmap.CompressFormat.PNG, 100, out))
                }
                bmp.recycle()
                assertTrue(file.isFile && file.length() > 1000)
                rendered += "${file.absolutePath}(${kb.width}x${kb.height})"
            }
        }
        Log.i("VoiceHintVisibilityTest", "SCREENSHOTS ${rendered.joinToString(" ")}")
    }

    private fun bitmapSha256(view: View): String {
        val bmp = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(bmp))
        val pixels = IntArray(bmp.width * bmp.height)
        bmp.getPixels(pixels, 0, bmp.width, 0, 0, bmp.width, bmp.height)
        bmp.recycle()
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(pixels.size * 4)
        for (i in pixels.indices) {
            val p = pixels[i]
            buf[i * 4] = (p ushr 24).toByte()
            buf[i * 4 + 1] = (p ushr 16).toByte()
            buf[i * 4 + 2] = (p ushr 8).toByte()
            buf[i * 4 + 3] = p.toByte()
        }
        return digest.digest(buf).joinToString("") { "%02x".format(it) }.take(16)
    }

    @Test fun reviewLargeTypeKeyLabelsAreFullyVisible() {
        val inst = InstrumentationRegistry.getInstrumentation()
        val issues = mutableListOf<String>()
        inst.runOnMainSync {
            for (tag in listOf("en-US", "zh-TW", "zh-CN")) {
                val ctx = configuredContext(tag, 2.0f, 320)
                val density = ctx.resources.displayMetrics.density
                val root = FrameLayout(ctx)
                val keyboard = KeyboardView(ctx, StubListener())
                root.addView(keyboard, FrameLayout.LayoutParams(-1, -2))
                keyboard.show(KeyboardView.Surface.VOICE, false)
                keyboard.setEnterLabel(ctx.getString(R.string.key_search))
                measureAndLayoutForDraw(root, (320*density).roundToInt(), (568*density).roundToInt())
                for (res in listOf(R.string.key_space, R.string.key_search, R.string.voice_marks)) {
                    val label = ctx.getString(res)
                    val v = findByText(root, label)
                    if (v == null || v.visibility != View.VISIBLE || v.paint.measureText(label) >
                        v.width - v.compoundPaddingLeft - v.compoundPaddingRight + 0.5f ||
                        v.layout == null || v.layout.getEllipsisCount(0) != 0) issues += "$tag/$label"
                }
            }
        }
        assertEquals("側鍵切字", emptyList<String>(), issues)
    }
}
