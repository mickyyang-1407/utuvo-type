package com.utuvo.type.core

/** 輸出形狀修整（同 Swift OutputShape）。 */
object OutputShape {

    private val inlineOrdinal = Regex("""(?:第([1-9][0-9]{0,2}|[一二三四五六七八九十]{1,3})(?:個(?!人|月|星期|禮拜|礼拜)|項|點|步)[ \t，,、：:]*|(?:^|(?<=[ \t\n，,、：:；;]))([1-9][0-9]{0,2}|[一二三四五六七八九十]{1,3})[.、)](?![0-9])[ \t]*)""")
    private val itemBridge = Regex("""(還有(?:最重要的)?|以及|最重要的)[ \t]*$""")
    private fun separator(c: Char) = c.isWhitespace() || c in "，,、；;"

    private val listHeading = Regex("""^([^。！？!?；;]{0,45}?(?:(?<![第零〇一二三四五六七八九十兩0-9這这那每哪])([兩两二三四五六七八九十2-9]|10)(?:件事情?|個重點|个重点|個步驟|个步骤|項任務|项任务|樣東西|样东西|項工作|项工作)|待辦事項|待办事项|清單|清单|會議重點|会议重点|要帶的東西|要买的东西|要買的東西|要带的东西|以下幾點|以下几点)(?:分別是|分别是|包括|有)?)(?:[ \t]*[：:，,][ \t]*|(?=第一)|(?<=有)|(?<=是))(.+)$""")
    private val packing = Regex("""^([^，,。！？!?；;]{0,24}?(?:要帶|要带|記得帶|记得带|要買|要买|記得買|记得买|幫我買|帮我买|請準備|请准备))[：:，, ]*()(.+)$""")
    private val narrative = Regex("""一起|然後|然后|順便|顺便|但是|因為|因为|就好|就行|的人|的時候|的时候|[嗎呢吧啊了](?:。|$)""")
    private val orderedSequence = Regex("""^(首先[，, ]?(?!我以為|我以为|以為|以为)[^，,。！？!?；;]+)[，,；;](?:\s*)((?:接著|接着|再來|再来|其次|然後|然后)[，, ]?[^，,。！？!?；;]+)[，,；;]\s*((?:最後|最后)[，, ]?[^，,。！？!?；;]+[。.]?)$""")
    private val boundary = Regex("""[、，；;]|(?<![0-9]),|,(?![0-9])|(?<![、，,；;\s])(?=還有|还有|以及)""")
    private val ordinalWord = Regex("""第([一二三四五六七八九十]|10|[1-9])(?![一二三四五六七八九十0-9年月週天季次章集名人頁位屆款代個个])""")
    private val stopList = Regex("""(?:不要|不用|別|别|無需|无需)(?:再|幫我|帮我)?(?:條列|条列|列出|列成|編號|编号|分點|分点)|(?:^|[，,、 ])(?:不對|不对|說錯|说错|更正|改成|我是說|我是说)""")
    private val tailQuestion = Regex("""[。！!](?=(?:你|妳|您|可以|麻煩|麻烦|請|请).{1,60}[?？]$)""")
    private fun spokenList(text: String): String? {
        if ('\n' in text || text.length > 1200) return null
        orderedSequence.matchEntire(text)?.let { steps ->
            return (1..3).joinToString("\n") { "$it. ${steps.groupValues[it]}" }
        }
        val declared = listHeading.matchEntire(text)
        val match = declared ?: packing.matchEntire(text) ?: return null
        val count = match.groups[2]?.value?.let { listOrdinal(it.replace('兩','二').replace('两','二')) }
        var body = match.groupValues[3]
        var suffix = ""
        tailQuestion.find(body)?.let {
            suffix = "\n" + body.substring(it.range.last + 1)
            body = body.take(it.range.last + 1)
        }
        if ('？' in body || '?' in body || '。' in body.dropLast(1)) return null
        val ordered = body.startsWith("第一")
        val spans = (if (ordered) ordinalWord else boundary).findAll(body).toList()
        if (spans.isEmpty() || spans.size > 10) return null
        if (ordered) {
            if (count != spans.size || spans.first().range.first != 0 ||
                spans.withIndex().any { (i, m) -> listOrdinal(m.groupValues[1]) != i + 1 }) return null
        } else if ('第' in body) return null
        val items = mutableListOf<String>()
        var start = 0
        for (span in spans) {
            if (!ordered || start != 0) items.add(body.substring(start, span.range.first).trim(::separator))
            start = span.range.last + 1
        }
        items.add(body.substring(start).trim(::separator))
        if (declared == null && (items.size < 3 || '、' !in body || items.any { it.length > 14 } ||
            narrative.containsMatchIn(body))) return null
        if (items.size !in 2..10 || (count != null && count != items.size) ||
            items.any { it.isEmpty() || it.length > 64 || it in listOf("還有","还有","以及") }) return null
        return match.groupValues[1] + "：" + items.mapIndexed { i, item -> "\n${i + 1}. $item" }.joinToString("") + suffix
    }

    /** Layout only; all item words/values remain, and labels must be exactly1…N. */
    fun expandingInlineNumberedList(text: String): String {
        if ('`' in text || "\n\n" in text) return text
        if (stopList.containsMatchIn(text)) return text
        val markers = inlineOrdinal.findAll(text).toList()
        if (markers.isEmpty()) return spokenList(text) ?: text
        listHeading.matchEntire(text)?.let { match ->
            val n = match.groups[2]?.value?.let { listOrdinal(it.replace('兩','二').replace('两','二')) }
            if (n != null && n != markers.size && match.groups[3]!!.range.first <= markers[0].range.first) return text
        }
        if (markers.size < 2 || markers.withIndex().any { (i, m) -> listOrdinal(m.groups[1]?.value ?: m.groupValues[2]) != i + 1 }) return text
        val bodies = markers.mapIndexed { i, m ->
            text.substring(m.range.last + 1, markers.getOrNull(i + 1)?.range?.first ?: text.length).trim(::separator)
        }.toMutableList()
        if (bodies.any { it.isEmpty() }) return text
        for (i in 0 until bodies.lastIndex) {
            val bridge = itemBridge.find(bodies[i]) ?: continue
            val before = bodies[i].substring(0, bridge.range.first).trim(::separator)
            if (before.isEmpty()) continue
            bodies[i] = before
            bodies[i + 1] = bridge.value.trim() + bodies[i + 1]
        }
        var intro = text.substring(0, markers.first().range.first).trim(::separator)
        if (intro.isNotEmpty() && !intro.endsWith(':') && !intro.endsWith('：')) intro += "："
        val lines = bodies.mapIndexed { i, body -> "${i + 1}. $body" }
        return (if (intro.isEmpty()) lines else listOf(intro) + lines).joinToString("\n")
    }

    private fun listOrdinal(value: String): Int? {
        value.toIntOrNull()?.let { return it }
        val digits = mapOf('一' to 1,'二' to 2,'三' to 3,'四' to 4,'五' to 5,'六' to 6,'七' to 7,'八' to 8,'九' to 9)
        if (value.length == 1) return if (value == "十") 10 else digits[value[0]]
        val parts = value.split('十')
        if (parts.size != 2 || parts.any { it.length > 1 }) return null
        val tens = if (parts[0].isEmpty()) 1 else digits[parts[0][0]] ?: return null
        val units = if (parts[1].isEmpty()) 0 else digits[parts[1][0]] ?: return null
        return tens * 10 + units
    }

    /**
     * 單行輸入框：把分段／條列的換行接回一行（換行在單行框裡可能直接觸發送出）。
     * 前面是英文字元（含 . , !）、後面是英數字時補一個空白，其餘直接接上。
     */
    fun singleLine(text: String): String {
        if (!text.contains('\n')) return text
        val g = SwiftText.graphemes(text)
        val out = StringBuilder()
        var i = 0
        while (i < g.size) {
            if (g[i] == "\n") {
                var j = i
                while (j < g.size && g[j] == "\n") j++
                val before = out.lastOrNull()
                val after = g.getOrNull(j)?.singleOrNull()
                if (before != null && after != null && before.code < 128 && !before.isWhitespace() && after.code < 128 && after.isLetterOrDigit()) {
                    out.append(' ')
                } else if (out.isNotEmpty() && endsWithLetterOrNumber(out) && startsNumberedItem(g, j)) {
                    // 編號清單接成一行（同 Swift，2026-10-22 W2-6）：「買牛奶\n2. 回信」→「買牛奶 2. 回信」。
                    out.append(' ')
                }
                i = j
                continue
            }
            out.append(g[i]); i++
        }
        return out.toString()
    }

    /** 最後一個字（字形叢集的第一個 scalar）是字母或數字：同 Swift `Character.isLetter || isNumber`。 */
    private fun endsWithLetterOrNumber(out: StringBuilder): Boolean {
        val last = SwiftText.graphemes(out.toString()).lastOrNull() ?: return false
        return SwiftText.isLetter(last) || SwiftText.isNumber(last)
    }

    /** 從 `index` 開始是「數字＋. ＋空白」（編號清單的一項）。 */
    private fun startsNumberedItem(g: List<String>, index: Int): Boolean {
        var k = index
        while (k < g.size && g[k].length == 1 && g[k][0] in '0'..'9') k++
        return k > index && k + 1 < g.size && g[k] == "." && g[k + 1] == " "
    }
}
