package com.utuvo.type

import android.view.KeyEvent
import android.view.inputmethod.InputConnection

/**
 * 唯一能改動輸入框的地方：聽寫、翻譯、改寫、問問題的結果，卡片上的「插入」、復原、背景整理換字，和使用者按的鍵，都走這裡。
 *
 * 真的要寫的那一刻，一定先核對現在這一格是不是[Slot]記住的那一格。不是就不寫、回傳false，
 * 由呼叫的人把字留在卡片和歷史。別的檔案不能自己碰輸入框（FieldExitTest會擋下來）。
 */
internal class FieldExit(
    private val fields: FieldTracker,
    private val sendKey: (Int) -> Unit = {},
    private val read: (InputConnection) -> Window? = ::extract,
    private val connection: () -> InputConnection?,
) {
    /** 使用者這一刻按的鍵：就是現在這一格。晚一點才寫的（例如選字重排）也先拿好這個，換了格就寫不進去。 */
    fun here() = Slot(fields.here)

    internal data class Window(val text: String, val offset: Int, val start: Int, val end: Int) {
        fun matches(from: Int, original: String) = from >= offset && text.regionMatches(from - offset, original, 0, original.length)
    }

    /** 滑出按鍵只撤回這一個動作。手指放開即清掉，不在敏感欄擷取。 */
    internal class KeyChange(
        val field: FieldTracker.Field, val inputSession: Any, val from: Int, val start: Int, val end: Int,
        val original: String, val inserted: String, val left: String, val right: String,
    ) {
        val caret get() = from + inserted.length
        fun matches(window: Window) = window.matches(from - left.length, left + inserted + right) &&
            (right.length == FLANK || window.offset + window.text.length == caret + right.length)
    }

    companion object {
        private const val FLANK = 16
        fun extract(ic: InputConnection): Window? {
            val value = ic.getExtractedText(android.view.inputmethod.ExtractedTextRequest(), 0) ?: return null
            val text = value.text?.toString() ?: return null
            val offset = value.startOffset
            if (offset !in 0..(Int.MAX_VALUE - text.length) || value.selectionStart !in 0..text.length ||
                value.selectionEnd !in 0..text.length) return null
            return Window(text, offset, offset + value.selectionStart, offset + value.selectionEnd)
        }
    }

    /** 講話時的那一格（[TurnSnapshot.field]）。 */
    fun at(field: FieldTracker.Field) = Slot(field)

    // 自己要求的選取沒能收回，先等使用者點回游標。不要保留原稿或 InputConnection。
    private var unresolved: FieldTracker.Field? = null

    inner class Slot(private val field: FieldTracker.Field) {
        private val inputSession = fields.inputSession
        /** 不存起來：等結果的期間系統可能重新連線，舊的連線寫不進去。 */
        private fun target(): InputConnection? {
            if (field !== fields.here || inputSession !== fields.inputSession) return null
            val ic = connection() ?: return null
            if (unresolved === field) {
                val now = read(ic) ?: return null
                if (now.start != now.end) return null
            }
            if (inputSession !== fields.inputSession) return null
            unresolved = null
            return ic
        }

        private fun restoreCaret(ic: InputConnection, initial: Window) {
            if (target() !== ic) return
            var left = read(ic)
            // 有些輸入框會縮短選取，或拒絕第一次還原。原文和位置仍完全相符才重試。
            repeat(2) {
                val current = left ?: return@repeat
                if (current.start == current.end || target() !== ic) return
                if (current.offset != initial.offset || current.text != initial.text || read(ic) != current) {
                    // 宿主改過文件，不猜測原游標。留著反白時先擋住下一鍵，直到使用者重新定位。
                    unresolved = field
                    return
                }
                if (target() !== ic) return
                ic.setSelection(initial.start, initial.end)
                left = read(ic)
            }
            if (left?.let { it.start == it.end } != true && target() === ic) unresolved = field
        }

        /** 還在這一格，而且輸入框連得上。 */
        val open: Boolean get() = target() != null

        fun before(length: Int): String? = target()?.getTextBeforeCursor(length, 0)?.toString()

        fun insert(text: String): Boolean = target()?.commitText(text, 1) == true

        private fun keyWindow(ic: InputConnection, before: Int): Window? {
            read(ic)?.let {
                // 只拿得到游標起點的截短視窗，無法核對左邊文字；改由周邊文字補齊。
                if (it.offset == 0 || it.start > it.offset) return it
            }
            if (android.os.Build.VERSION.SDK_INT < 31) return null
            val near = ic.getSurroundingText(before, FLANK, 0) ?: return null
            val text = near.text.toString()
            if (near.offset !in 0..(Int.MAX_VALUE - text.length) ||
                near.selectionStart !in 0..text.length || near.selectionEnd !in 0..text.length) return null
            return Window(text, near.offset, near.offset + near.selectionStart, near.offset + near.selectionEnd)
        }

        /** 退格前取得跟 [rememberKey] 同一來源的游標前文字，避免快取與全文視窗不一致。 */
        fun keyBefore(length: Int): String? {
            val ic = target() ?: return null
            val w = keyWindow(ic, length) ?: return ic.getTextBeforeCursor(length, 0)?.toString()
            val end = maxOf(0, minOf(w.start, w.end) - w.offset)
            return w.text.substring(maxOf(0, end - length), end)
        }

        /** 一般按鍵只問游標兩旁一小段，絕對位置未知時保留打字，停用滑出復原。 */
        fun rememberKey(inserted: String, replacing: String = ""): KeyChange? = runCatching {
            if (field.secret) return null
            val ic = target() ?: return null
            val w = keyWindow(ic, FLANK + replacing.length) ?: return null
            val end = maxOf(w.start, w.end)
            val from = if (w.start == w.end) end - replacing.length else minOf(w.start, w.end)
            if (from < w.offset || from > Int.MAX_VALUE - inserted.length) return null
            val relative = from - w.offset
            val original = w.text.substring(relative, end - w.offset)
            if (w.start == w.end && original != replacing || original.isEmpty() && inserted.isEmpty()) return null
            val left = w.text.substring(maxOf(0, relative - FLANK), relative)
            val right = w.text.substring(end - w.offset).take(FLANK)
            KeyChange(field, inputSession, from, w.start, w.end, original, inserted, left, right)
        }.getOrNull()

        fun undoKey(change: KeyChange, replay: Boolean = false): Boolean {
            if (field !== change.field || inputSession !== change.inputSession || field.secret) return false
            val ic = target() ?: return false
            val back = if (replay) "" else change.original
            val at = change.caret
            if (!write(at, at, change.from, change.inserted, back) {
                    target() === ic && read(ic)?.let(change::matches) == true
                }) return false
            if (!replay && change.start != change.end && target() === ic) {
                val w = read(ic) ?: return false
                if (w.start != change.from + back.length || w.end != w.start || !w.matches(change.from, back)) return false
                if (target() !== ic) return false
                ic.setSelection(change.start, change.end)
            }
            return true
        }

        fun compose(text: String): Boolean = target()?.setComposingText(text, 1) == true

        fun delete(before: Int, after: Int = 0): Boolean = target()?.deleteSurroundingText(before, after) == true

        /** 只有游標前的完整字元核對得上，才指定 UTF-16 長度。選取或位置不明時交給宿主退一鍵。 */
        fun backspace(change: KeyChange?) {
            if (change == null || change.start != change.end || change.original.length <= 1) {
                press(KeyEvent.KEYCODE_DEL)
                return
            }
            if (field !== change.field || inputSession !== change.inputSession || field.secret) return
            val ic = target() ?: return
            fun unchanged(): Boolean {
                if (target() !== ic) return false
                val w = read(ic) ?: return false
                return w.start == change.start && w.end == change.end &&
                    w.matches(change.from - change.left.length, change.left + change.original + change.right) &&
                    target() === ic
            }
            // 算好表情符號長度後，宿主仍可能改字。回傳 false 也可能已刪，兩次動作前都要核對。
            if (!unchanged() || delete(change.original.length)) return
            if (unchanged()) press(KeyEvent.KEYCODE_DEL)
        }

        /** 刪掉游標前[before]、後[after]個字，換成[text]。 */
        fun replace(before: Int, after: Int, text: String, expected: String? = null): Boolean {
            val w = read(target() ?: return false) ?: return false
            if (w.start != w.end || before !in 0..(w.start - w.offset) ||
                after !in 0..(w.text.length - (w.end - w.offset))) return false
            val from = w.start - before
            val original = w.text.substring(from - w.offset, w.end - w.offset + after)
            if (expected != null && expected != original) return false
            return write(w.start, w.end, from, original, text)
        }

        /** 沒有完整位置時，只允許本機、無選取、無復原的普通聽寫。 */
        fun localInsert(position: Int, text: String): Boolean {
            if (android.os.Build.VERSION.SDK_INT < 31 || text.isEmpty()) return false
            val ic = target() ?: return false
            fun cursor(at: Int, before: String): Boolean {
                val w = ic.getSurroundingText(before.length, 0, 0) ?: return false
                return w.offset >= 0 && w.selectionStart == w.selectionEnd &&
                    w.selectionStart == at - w.offset && w.text.toString().endsWith(before)
            }
            return cursor(position, "") && target() === ic && ic.commitText(text, 1) &&
                target() === ic && cursor(position + text.length, text)
        }

        /**
         * 只提交一次，不先刪。跨程序送出動作成功不表示文字已改，批次結束後必須讀回。
         * 只有本次主動改出的選取還在、原稿也沒變，才可以還原游標。
         */
        fun write(start: Int, end: Int, from: Int, original: String, text: String,
                  allowed: () -> Boolean = { true }): Boolean {
            val ic = target() ?: return false
            val initial = read(ic) ?: return false
            if (initial.start != start || initial.end != end || !initial.matches(from, original) ||
                from > Int.MAX_VALUE - text.length || !allowed()) return false
            val until = from + original.length
            val select = minOf(start, end) != from || maxOf(start, end) != until
            if (select && (start != end || start !in from..until)) return false
            fun sameSelection(): Boolean {
                if (target() !== ic) return false
                val w = read(ic) ?: return false
                return w.offset == initial.offset && w.text == initial.text &&
                    minOf(w.start, w.end) == from && maxOf(w.start, w.end) == until
            }
            var accepted = false
            var attempted = false
            ic.beginBatchEdit()
            try {
                if (target() === ic && (!select || ic.setSelection(from, until)) &&
                    sameSelection() && allowed() && target() === ic) {
                    attempted = true
                    accepted = ic.commitText(text, 1)
                }
            } finally {
                ic.endBatchEdit()
                if (select) restoreCaret(ic, initial)
            }
            // 有的宿主先套用過濾器，部分改字後才回 false。先確認實際結果才決定是否要復原。
            if (!attempted || target() !== ic) return false
            val result = read(ic) ?: return false
            val caret = from + text.length
            if (result.start != caret || result.end != caret || !result.matches(from, text)) {
                // LengthFilter 可能只接受一部分。只有讀回值等於「原稿中間換成嚴格前綴」才補回，
                // 不猜測宿主的自動更正，也不觸碰移動後的選取或其他變更。
                val count = result.end - from
                if (result.start == result.end && count in 0 until text.length && initial.offset == result.offset) {
                    val partial = text.take(count)
                    val observed = initial.text.replaceRange(from - initial.offset, until - initial.offset, partial)
                    if (observed == result.text && partial != original && target() === ic && read(ic) == result) {
                        ic.beginBatchEdit()
                        try {
                            if (target() === ic && ic.setSelection(from, result.end) && target() === ic &&
                                read(ic) == result.copy(start = from) && target() === ic) {
                                ic.commitText(original, 1)
                                val restored = read(ic)
                                if (restored == initial.copy(start = until, end = until) && target() === ic) ic.setSelection(start, end)
                            }
                        } finally {
                            ic.endBatchEdit()
                            // 補寫本身也可能被拒絕，甚至把剛設的選取擴大到原文。
                            // 只接受原本的選取，否則解除這次反白；無法解除時擋住下一鍵。
                            if (target() === ic && read(ic) != initial) restoreCaret(ic, result)
                        }
                    }
                }
                return false
            }
            // 同一視窗還能比較相鄰文字，防止宿主只移動游標、過濾或另貼了一份相同文字。
            // 視窗被截短或移動時，光靠游標前後幾個字相同，無法證明重複的字真的插入了。
            if (!accepted || initial.offset != result.offset ||
                initial.text.length.toLong() + text.length - original.length != result.text.length.toLong()) return false
            val left = from - initial.offset
            val right = until - initial.offset
            return result.text.regionMatches(0, initial.text, 0, left) &&
                result.text.regionMatches(left + text.length, initial.text, right, initial.text.length - right)
        }

        fun select(start: Int, end: Int, write: () -> Unit) {
            val ic = target() ?: return
            ic.beginBatchEdit()
            try { if (target() === ic && ic.setSelection(start, end) && target() === ic) write() } finally { ic.endBatchEdit() }
        }

        fun action(id: Int) { target()?.performEditorAction(id) }

        fun press(keyCode: Int) { if (target() != null) sendKey(keyCode) }
    }
}

/** Activity 的試打區，只恢復本機旋轉前的選取，不經鍵盤連線。 */
internal fun restorePracticeSelection(field: android.widget.EditText, start: Int, end: Int) {
    field.setSelection(start, end)
}
