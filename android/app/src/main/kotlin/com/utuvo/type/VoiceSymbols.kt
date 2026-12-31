package com.utuvo.type

import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.widget.LinearLayout
import android.widget.TextView

/** A replacement is valid only for the original selection and punctuation. */
data class MarkTarget(val offset: Int, val mark: Char)

internal object VoiceSymbols {
    val emoji = listOf(
        "😀 😂 🥹 😍 🥰 😘 🤣 😊 😎 🥳 😅 😭 😡 🤔",
        "👍 👏 🙏 🫶 👌 🤝 💪 ✌️ 👋 🙌 🤞 👊 🤟 👎",
        "❤️ 🧡 💛 💚 💙 💜 🩷 🩵 🤍 🖤 💕 💖 💔 ❤️‍🔥",
        "🐶 🐱 🐰 🐻 🐼 🐣 🦊 🌸 🌹 🌻 🍀 🌈 ☀️ 🌙",
        "🎉 🎂 🎁 🥂 🍻 ☕️ 🍰 🔥 ✨ ⭐️ 💯 ✅ 🎵 🎤"
    ).map { it.split(' ') }
    val full = "，。、？！：；「」（）…—～@"
    val half = ",.?!:;'\"()-/_#@"
}

/** The panel occupies the existing voice area, including the toolbar. */
internal class VoiceSymbolPanel(
    context: Context, private val listener: KeyboardView.Listener,
    private val ink: Int, private val normal: Int, private val control: Int, private val accent: Int,
    private val dismiss: () -> Unit
) : LinearLayout(context) {
    private val gap = (resources.displayMetrics.density * 2).toInt()
    private val rows = List(3) {
        LinearLayout(context).also { addView(it, LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f)) }
    }

    init {
        orientation = VERTICAL
        setPadding(gap * 3, gap * 3, gap * 3, gap * 3)
        isClickable = true
    }

    private fun key(row: Int, label: String, size: Int, command: Boolean = false, action: (TextView) -> Unit): TextView {
        val key = TextView(context).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(ink)
            isSingleLine = true
            includeFontPadding = false
            setAutoSizeTextTypeUniformWithConfiguration(10, size, 1, TypedValue.COMPLEX_UNIT_DIP)
            background = GradientDrawable().apply {
                cornerRadius = gap * 4f
                setColor(if (command) control else normal)
            }
            KeyFeedback.bindReleaseKey(this) { action(this) }
        }
        rows[row].addView(key, LayoutParams(0, LayoutParams.MATCH_PARENT, 1f).apply { setMargins(gap, gap, gap, gap) })
        return key
    }

    private fun select(key: TextView, selected: Boolean) {
        key.isSelected = selected
        (key.background as GradientDrawable).setColor(if (selected) accent else control)
        key.setTextColor(if (selected) android.graphics.Color.WHITE else ink)
    }

    private fun closeKey() {
        key(2, "✕", 20, true) { dismiss() }.contentDescription = context.getString(R.string.answer_close)
    }

    fun emoji() {
        val glyphs = List(14) { i -> key(i / 7, "", 27) { listener.onInsert(it.text.toString()) } }
        val tabs = mutableListOf<TextView>()
        fun display(index: Int) {
            glyphs.forEachIndexed { i, glyph -> glyph.text = VoiceSymbols.emoji[index][i] }
            tabs.forEachIndexed { i, tab -> select(tab, index == i) }
        }
        val labels = context.resources.getStringArray(R.array.voice_emoji_categories)
        listOf("😀", "👍", "❤️", "🐾", "🎁").forEachIndexed { i, symbol ->
            tabs += key(2, symbol, 22, true) { display(i) }.apply { contentDescription = labels[i] }
        }
        key(2, "⌫", 23, true) { listener.onDelete() }.contentDescription = context.getString(R.string.key_delete)
        closeKey()
        display(0)
    }

    fun marks(language: DictationLanguage) {
        val target = listener.markTarget()
        val replace = key(2, context.getString(R.string.voice_replace), 14, true) {
            select(it, !it.isSelected)
        }
        replace.isEnabled = target != null
        if (target == null) replace.alpha = 0.46f
        val marks = List(15) { i ->
            key(i / 6, "", 23) {
                val symbol = it.text.toString()
                dismiss()
                if (replace.isSelected && target != null) listener.replaceMark(target, symbol)
                else listener.onInsert(symbol)
            }
        }
        var half = language == DictationLanguage.ENGLISH || language == DictationLanguage.KOREAN
        fun display(toggle: TextView) {
            val page = if (half) VoiceSymbols.half else VoiceSymbols.full
            marks.forEachIndexed { i, mark -> mark.text = page[i].toString() }
            toggle.setText(if (half) R.string.voice_full else R.string.voice_half)
        }
        val toggle = key(2, "", 14, true) { half = !half; display(it) }
        rows[2].removeView(toggle)
        rows[2].addView(toggle, 1)
        closeKey()
        display(toggle)
    }
}
