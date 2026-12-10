package com.utuvo.type.core

/**
 * 短句快路徑（Swift `Sources/UTUVOTypeCore/CleanupFastPath.swift` 的逐條移植）。
 */
object CleanupFastPath {
    const val maxLength = 40

    private val fillers = listOf("呃", "嗯", "痾", "那個", "就是說", "然後就是", "um", "uh")
    private val corrections = listOf("不對", "改成", "我是說", "應該是", "抱歉", "actually", "i mean")
    private val listCues = listOf("第一", "第二", "第三", "首先", "然後", "接著", "、")
    private val numberUnits = setOf('點', '時', '分', '塊', '元', '號', '月', '日', '萬', '千')
    private val hanNumerals = setOf('零', '一', '二', '三', '四', '五', '六', '七', '八', '九', '十', '百', '千', '萬', '兩')

    fun alreadyFinal(text: String, hasCustomPreset: Boolean = false): Boolean {
        if (hasCustomPreset) return false
        val trimmed = text.trim()
        if (trimmed.length < 2 || trimmed.length > maxLength) return false
        val last = trimmed.lastOrNull() ?: return false
        if (last !in "。！？!?.…") return false

        val lowered = trimmed.lowercase()
        if (fillers.any { lowered.contains(it) }) return false
        if (corrections.any { lowered.contains(it) }) return false
        if (Normalizer.applySelfCorrection(trimmed) != trimmed || Normalizer.hasCorrectionCue(trimmed)) return false
        if (listCues.any { lowered.contains(it) }) return false
        if (trimmed.any { it in "#*`" }) return false
        if (trimmed.contains("\n") || trimmed.startsWith("- ") || trimmed.startsWith("• ")) return false
        if (needsNumberFormatting(trimmed)) return false
        return true
    }

    private fun needsNumberFormatting(text: String): Boolean {
        if (text.any { it.code < 0x80 && it.isDigit() }) return true
        for (i in text.indices) {
            if (text[i] in hanNumerals && i + 1 < text.length && text[i + 1] in numberUnits) {
                return true
            }
        }
        return false
    }
}
