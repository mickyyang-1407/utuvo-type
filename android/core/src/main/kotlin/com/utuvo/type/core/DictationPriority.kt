package com.utuvo.type.core

/** Same policy as Swift DictationPriority. Only known words can leave this function. */
object DictationPriority {
    fun terms(state: DictionarySync, products: List<String>, packs: List<String>,
              before: String = "", after: String = "", labels: List<String> = emptyList(),
              now: Double = System.currentTimeMillis() / 1000.0): List<String> {
        val recent = state.entries.values.asSequence()
            .filter { it.source == DictionarySync.Source.AUTO && !it.output.isNullOrEmpty() && now - it.at in 0.0..604800.0 }
            .sortedWith(compareByDescending<DictionarySync.Entry> { it.at }.thenBy { it.output })
            .mapNotNull { it.output }.distinct().take(3).toList()
        val fields = (listOf(before.takeLast(500), after.take(200)) + labels.map { it.take(120) }).map { it.lowercase() }
        if (fields.all { it.isEmpty() }) return recent
        val personal = state.live.map { (source, output) -> output.ifEmpty { source } }
        val candidates = personal + products + packs.filterNot { it in AsrHints.EXCLUSIONS }
        val matches = candidates.asSequence().distinct().filter { it.length in 2..40 && it !in recent }
            .mapNotNull { term ->
                val word = term.lowercase()
                val distance = fields.indices.mapNotNull fieldMatch@{ index ->
                    val field = fields[index]
                    val start = if (index == 0) field.lastIndexOf(word) else field.indexOf(word)
                    if (start < 0) return@fieldMatch null
                    val end = start + word.length
                    if (asciiWord(word.first()) && asciiWord(field.getOrNull(start - 1)) ||
                        asciiWord(word.last()) && asciiWord(field.getOrNull(end))) return@fieldMatch null
                    when (index) { 0 -> field.length - end; 1 -> start; else -> 1000 + index }
                }.minOrNull()
                distance?.let { term to it }
            }.sortedWith(compareBy<Pair<String, Int>> { it.second }.thenByDescending { it.first.length }.thenBy { it.first })
        return recent + matches.take(6).map { it.first }
    }

    private fun asciiWord(c: Char?) = c != null && (c in 'a'..'z' || c in '0'..'9' || c == '_')
}
