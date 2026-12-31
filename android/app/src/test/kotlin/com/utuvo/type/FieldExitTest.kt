package com.utuvo.type

import android.text.InputType
import android.view.inputmethod.InputConnection
import java.io.File
import java.lang.reflect.Proxy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 字要進輸入框只有一個出口，而且一定先核對是不是當初那一格。 */
class FieldExitTest {
    private val writes = mutableListOf<String>()
    private var connected = true
    private var window = FieldExit.Window("前文", 0, 2, 2)
    private val connection = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(InputConnection::class.java)) { _, method, args ->
        if (method.name == "getTextBeforeCursor") "前文" else {
            writes += method.name + args.orEmpty().joinToString(",", "(", ")")
            when (method.name) {
                "setSelection" -> window = window.copy(start = args[0] as Int, end = args[1] as Int)
                "commitText" -> {
                    val text = args[0].toString()
                    val end = window.start + text.length
                    window = FieldExit.Window(window.text.replaceRange(window.start, window.end, text), 0, end, end)
                }
            }
            true
        }
    } as InputConnection
    private val fields = FieldTracker()
    private val exit = FieldExit(fields, { writes += "key($it)" }, read = { window }) { connection.takeIf { connected } }
    private fun open(id: Int) =
        fields.start("chat", FieldKey("chat", id, InputType.TYPE_CLASS_TEXT), restarting = false, secret = false, now = 0)

    private fun everything(slot: FieldExit.Slot) = listOf(slot.insert("字"), slot.compose("字"), slot.delete(1), slot.replace(1, 0, "字"))
        .also { slot.select(0, 1) { writes += "選取之後" }; slot.action(1); slot.press(67) }

    @Test fun backspaceCannotApplyTheOldGraphemeLengthToNewText() {
        open(1)
        val slot = exit.here()
        window = FieldExit.Window("Demo👍", 0, 6, 6)
        val saved = requireNotNull(slot.rememberKey("", "👍"))
        window = FieldExit.Window("DemoXY", 0, 6, 6)
        slot.backspace(saved)
        assertEquals("點擊後原文改了，不能照上一個字元的長度刪除", emptyList<String>(), writes)
    }

    @Test fun movingExtractedWindowCannotPretendARepeatedCharacterWasInserted() {
        open(1)
        val original = "甲".repeat(100)
        var observed = FieldExit.Window(original, 0, 40, 40)
        val host = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(InputConnection::class.java)) { _, method, _ ->
            // 輸入框吞掉新字，只把游標和可見區往後移。前後文和打算插入的字都剛好一樣。
            if (method.name == "commitText") observed = FieldExit.Window(original.drop(1), 1, 41, 41)
            true
        } as InputConnection
        val guarded = FieldExit(fields, read = { observed }) { host }
        assertFalse("沒有插入證據就不能開放復原", guarded.here().write(40, 40, 40, "", "甲"))
        assertEquals(original.drop(1), observed.text)
    }

    @Test fun failedReturnAfterTruncationRestoresOnlyTheProvenPartialChange() {
        open(1)
        val initial = FieldExit.Window("前原後", 0, 2, 2)
        var observed = initial
        val host = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(InputConnection::class.java)) { _, method, args ->
            when (method.name) {
                "setSelection" -> { observed = observed.copy(start = args[0] as Int, end = args[1] as Int); true }
                "commitText" -> {
                    val value = args[0].toString()
                    val piece = value.take(1)
                    val caret = observed.start + piece.length
                    observed = FieldExit.Window(observed.text.replaceRange(observed.start, observed.end, piece), 0, caret, caret)
                    value == piece
                }
                else -> true
            }
        } as InputConnection
        val guarded = FieldExit(fields, read = { observed }) { host }
        assertFalse(guarded.here().write(2, 2, 1, "原", "新稿"))
        assertEquals(initial, observed)
    }

    @Test fun writesOnlyIntoTheFieldItWasMadeFor() {
        open(1)
        val spoken = exit.at(fields.here); val key = exit.here()
        assertTrue(spoken.open); assertEquals("前文", spoken.before(2))
        assertEquals(List(4) { true }, everything(spoken)); assertTrue("選取之後" in writes && "key(67)" in writes)

        for (move in listOf({ open(2) }, { open(1) })) {   // 換到另一格，或換回來（認不出是不是同一格）
            writes.clear(); move()
            for (slot in listOf(spoken, key)) {
                assertFalse(slot.open); assertEquals(null, slot.before(2))
                assertEquals(List(4) { false }, everything(slot))
            }
            assertEquals("什麼都不能寫進新的一格", emptyList<String>(), writes)
        }
    }

    @Test fun noConnectionMeansNotWritten() {
        open(1); connected = false
        val slot = exit.here()
        assertFalse(slot.open); assertFalse(slot.insert("字")); assertFalse(slot.replace(0, 0, "字"))
        connected = true
        assertTrue("同一格重新連上之後照常", slot.insert("字"))
    }

    // ── 原始碼檢查：以後新增的路也只能走這個出口 ──

    /** 系統提供的、會改動輸入框的每一個動作。 */
    private val writers = Regex("""\b(commitText|commitCompletion|commitCorrection|commitContent|setComposingText|setComposingRegion|finishComposingText|""" +
        """deleteSurroundingText(InCodePoints)?|replaceText|setSelection|performEditorAction|performContextMenuAction|performSpellCheck|performHandwritingGesture|""" +
        """performPrivateCommand|sendKeyEvent|sendKeyChar|sendDownUpKeyEvents|sendDefaultEditorAction)\b""")
    private val sources = File("src/main/kotlin/com/utuvo/type").listFiles().orEmpty().filter { it.name.endsWith(".kt") }

    /** 去掉註解，換行留著（行號才對得上）。 */
    private fun code(text: String) = text
        .replace(Regex("""/\*[\s\S]*?\*/""")) { m -> m.value.filter { it == '\n' } }
        .replace(Regex("""(?<![:"])//.*"""), "")

    /** 在出口以外碰到輸入框的每一行；做出口時把按鍵交給它的那一次不算。 */
    private fun outside(name: String, text: String): List<String> = if (name == "FieldExit.kt") emptyList() else
        code(text).replace("FieldExit(fields, ::sendDownUpKeyEvents)", "").lines().mapIndexedNotNull { i, line ->
            writers.find(line)?.let { "$name:${i + 1} ${it.value}" }
        }

    /** 每一個函式的名字和它用了哪幾次[what]。 */
    private fun callers(text: String, what: Regex): Set<String> {
        var name = ""
        return code(text).lines().flatMap { line ->
            Regex("""^\s*(?:(?:private|internal|override|inline)\s+)*fun\s+(\w+)""").find(line)?.let { name = it.groupValues[1] }
            what.findAll(line).map { name }.toList()
        }.toSet()
    }

    @Test fun onlyTheExitTouchesTheTextField() {
        assertTrue("找不到原始碼", sources.any { it.name == "FieldExit.kt" } && sources.any { it.name == "UTUVOImeService.kt" })
        assertEquals("只能經過FieldExit", emptyList<String>(), sources.flatMap { outside(it.name, it.readText()) })
        // 這個檢查真的會抓到：假裝有人直接寫
        assertEquals(listOf("UTUVOImeService.kt:2 commitText", "UTUVOImeService.kt:3 setSelection"),
            outside("UTUVOImeService.kt", "/* commitText */\nval a = ic?.commitText(text, 1) // 貼上\nic.setSelection(0, 1)\n// ic.setComposingText"))
        assertEquals(listOf("New.kt:1 sendDownUpKeyEvents"), outside("New.kt", "service.sendDownUpKeyEvents(67)"))
    }

    /** 「現在這一格」只給使用者按的鍵用。語音的結果要拿當初講話的那一格（slotOf），不然又會貼到別的地方。 */
    @Test fun onlyKeysUseTheCurrentField() {
        val keys = setOf("replaceMark", "refreshComposition", "scheduleRerank", "commitComposition", "insert", "delete", "space", "undoDelete",
            "undoCompose", "deleteCharsBeforeCursor", "enter", "pickCandidate", "pickAssociation", "pickEnglishSuggestion")
        val used = callers(sources.single { it.name == "UTUVOImeService.kt" }.readText(), Regex("""\bexit\.here\(\)"""))
        assertEquals("這些不是使用者按的鍵", keys, used)
        assertEquals("deliver", callers("fun deliver(raw: String) {\n    exit.here().insert(raw)\n}", Regex("""\bexit\.here\(\)""")).single())
        val at = callers(sources.single { it.name == "UTUVOImeService.kt" }.readText(), Regex("""\bexit\.at\("""))
        assertEquals("講話的那一格、卡片的那一格", setOf("slotOf", "insertAnswerAtCursor"), at)
        assertEquals("別的檔案不能自己做一個出口", listOf("FieldExit.kt", "UTUVOImeService.kt"),
            sources.filter { Regex("""\bFieldExit\(""").containsMatchIn(code(it.readText())) }.map { it.name }.sorted())
    }

    private fun refusal(clamp: Boolean, restoreFailures: Int) {
        open(1)
        val original = FieldExit.Window("first\nsecond", 0, 3, 3)
        var observed = original
        var rejects = restoreFailures
        var commits = 0
        val host = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(InputConnection::class.java)) { _, method, args ->
            when (method.name) {
                "setSelection" -> {
                    val start = args[0] as Int
                    val end = args[1] as Int
                    when {
                        start == end && rejects-- > 0 -> false
                        else -> {
                            observed = observed.copy(start = start, end = if (clamp && start != end) end - 1 else end)
                            true
                        }
                    }
                }
                "commitText" -> { commits++; false }
                else -> true
            }
        } as InputConnection
        val guarded = FieldExit(fields, read = { observed }) { host }
        assertFalse(guarded.here().write(3, 3, 0, original.text, "short"))
        assertEquals(if (clamp) 0 else 1, commits)
        if (restoreFailures < 2) assertEquals("下一鍵不得覆蓋原文", original, observed)
        else {
            assertFalse("全選未還原時須擋住下一鍵", guarded.here().insert("x"))
            assertEquals("不能把第二次寫入送進去", 1, commits)
            observed = original
            assertTrue("點回自己的游標之後要能繼續打", guarded.here().open)
            guarded.here().insert("x")
            assertEquals(2, commits)
        }
    }

    @Test fun stubbornHostCannotApplyNextKeyToUnrestoredRange() = refusal(false, 10)
    @Test fun clampedSelectionDoesNotLeaveOriginalHighlighted() = refusal(true, 0)
    @Test fun refusedFirstCaretRestoreDoesNotLeaveOriginalHighlighted() = refusal(false, 1)

    private fun concurrentEdit(duringSelection: Boolean) {
        open(1)
        val initial = FieldExit.Window("前原稿後", 0, 2, 2)
        var observed = initial
        var commits = 0
        val host = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(InputConnection::class.java)) { _, method, args ->
            when (method.name) {
                "setSelection" -> {
                    observed = observed.copy(start = args[0] as Int, end = args[1] as Int)
                    if (duringSelection) observed = observed.copy(text = "新原稿後")
                    true
                }
                "commitText" -> {
                    commits++
                    if (commits == 1) observed = observed.copy(text = "新原稿後")
                    false
                }
                else -> true
            }
        } as InputConnection
        val guarded = FieldExit(fields, read = { observed }) { host }
        assertFalse(guarded.here().write(2, 2, 1, "原稿", "代筆"))
        val expected = if (duringSelection) 0 else 1
        assertEquals("選取期間旁邊的字變了，不可接著寫", expected, commits)
        assertEquals("新原稿後", observed.text)
        if (observed.start != observed.end) {
            assertFalse(guarded.here().insert("x"))
            assertEquals("原稿仍反白，不得再送下一鍵", expected, commits)
            observed = observed.copy(start = 4, end = 4)
        }
        assertTrue("使用者改回游標後不應持續擋住打字", guarded.here().open)
    }

    @Test fun changeWhileSelectingStopsReplacement() = concurrentEdit(true)
    @Test fun changedDocumentWithStuckSelectionAlsoBlocksNextKey() = concurrentEdit(false)

    /** 宿主截短插入，補救時又把選取範圍夾到別處。不能留下反白給下一個英文字母覆寫。 */
    private fun partialSelection(rejectRestore: Boolean) {
        open(7)
        var state = FieldExit.Window("原稿後文", 0, 2, 2)
        var commits = 0
        val host = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(InputConnection::class.java)) { _, method, args ->
            when (method.name) {
                "setSelection" -> {
                    val start = args[0] as Int
                    val end = args[1] as Int
                    if (start == end && rejectRestore) false else {
                        // 原本只要收回「新」，宿主卻反白到「原稿」。
                        state = state.copy(start = if (start != end) 0 else start, end = end)
                        true
                    }
                }
                "commitText" -> {
                    commits++
                    val piece = args[0].toString().take(1)
                    val caret = state.start + piece.length
                    state = FieldExit.Window(state.text.replaceRange(state.start, state.end, piece), 0, caret, caret)
                    true
                }
                else -> true
            }
        } as InputConnection
        val guarded = FieldExit(fields, read = { state }) { host }
        assertFalse(guarded.here().write(2, 2, 2, "", "新增"))
        assertEquals("原稿新後文", state.text)
        if (rejectRestore) {
            assertFalse("還選到原稿，不得收下一個字", guarded.here().insert("q"))
            assertEquals(1, commits)
            state = state.copy(start = 3, end = 3)
            assertTrue(guarded.here().open)
        } else {
            assertEquals("補救失敗時也要解除反白", 3, state.start)
            assertEquals(3, state.end)
        }
        assertTrue(guarded.here().insert("q"))
        assertEquals("原稿新q後文", state.text)
    }

    @Test fun partialRollbackNeverLeavesOriginalSelected() = partialSelection(false)
    @Test fun partialRollbackBlocksNextCharacterUntilCaretIsSafe() = partialSelection(true)

    private fun sameLookingInput(restart: Boolean) = fields.start(
        "chat", FieldKey("chat", 0x7f040001, InputType.TYPE_CLASS_TEXT, hint = "Message"),
        restarting = restart, secret = false, now = 10
    )

    @Test fun restartingAnIdenticalEditorRevokesAlreadyCapturedWrites() {
        sameLookingInput(false)
        val slot = exit.here()
        val old = fields.here
        sameLookingInput(true)
        assertTrue("同一欄仍可交還預覽", old === fields.here)
        assertFalse("不沿用按鍵、整理或復原的寫入權", slot.insert("過期"))
        assertEquals("前文", window.text)
        assertTrue(exit.here().insert("新"))
        assertEquals("前文新", window.text)
    }

    private fun reconnectDuringWrite(duringBatch: Boolean) {
        sameLookingInput(false)
        val old = fields.here
        var changes = 0
        var commits = 0
        val host = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(InputConnection::class.java)) { _, method, args ->
            when (method.name) {
                "beginBatchEdit" -> if (duringBatch) sameLookingInput(true)
                "setSelection" -> {
                    changes++
                    window = window.copy(start = args[0] as Int, end = args[1] as Int)
                    if (!duringBatch) sameLookingInput(true)
                }
                "commitText" -> commits++
            }
            true
        } as InputConnection
        val guarded = FieldExit(fields, read = { window }) { host }
        assertFalse(guarded.here().write(2, 2, 0, "前文", "新"))
        assertTrue(old === fields.here)
        assertEquals("不得對重連後的新欄位寫字", 0, commits)
        assertEquals("重連後不應修改新欄位的選取", if (duringBatch) 0 else 1, changes)
    }

    @Test fun reconnectAtBeginBatchRevokesTheSelection() = reconnectDuringWrite(true)
    @Test fun reconnectAtSelectionRevokesTheCommit() = reconnectDuringWrite(false)
}
