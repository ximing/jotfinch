package plus.aimo.jotfinch

// Editor offsets are UTF-16 offsets inside Android's Editable. Only strings and runs cross the wire.
data class Caret(val row: Int, val col: Int)
fun List<Block>.point(offset: Int): Caret {
    var i = offset.coerceAtLeast(0)
    for ((row, block) in withIndex()) {
        val n = block.plain.length
        if (i <= n || row == lastIndex) return Caret(row, i.coerceAtMost(n))
        i -= n + 1
    }
    return Caret(0, 0)
}
fun List<Block>.flat() = joinToString("\n") { it.plain }
fun List<Block>.start(row: Int) = take(row).sumOf { it.plain.length + 1 }

private fun List<Run>.slice(from: Int, to: Int): List<Run> {
    var start = 0
    return mapNotNull { run ->
        val l = maxOf(0, from - start)
        val r = minOf(to - start, run.text.length)
        start += run.text.length
        if (l >= r) null else run.copy(text = run.text.substring(l, r))
    }
}
private fun List<Run>.compact(): List<Run> {
    val result = arrayListOf<Run>()
    for (run in this) {
        if (run.text.isEmpty()) continue
        val prev = result.lastOrNull()
        if (prev != null && prev.size == run.size && prev.bold == run.bold)
            result[result.lastIndex] = run.copy(text = prev.text + run.text)
        else result += run
    }
    return result
}

fun List<Block>.format(from: Int, to: Int, change: (Run) -> Run): List<Block> {
    var i = 0
    return map { block ->
        val length = block.plain.length
        val l = (from - i).coerceIn(0, length)
        val r = (to - i).coerceIn(0, length)
        i += length + 1
        val runs = block.runs
        if (l == r || block.type == "image") block
        else block.copy(runs = (runs.slice(0, l) + runs.slice(l, r).map(change) + runs.slice(r, length)).compact())
    }
}
fun List<Block>.styleAt(offset: Int): Run {
    val p = point(offset)
    val index = maxOf(p.col - 1, 0)
    return get(p.row).runs.slice(index, index + 1).firstOrNull()?.copy(text = "") ?: Run("")
}

fun List<Block>.replace(from: Int, removed: Int, input: String, style: Run = styleAt(from)): List<Block> {
    val a = point(from)
    val b = point(from + removed)
    val first = get(a.row)
    val last = get(b.row)
    val before = take(a.row)
    val after = drop(b.row + 1)
    if (first.type in setOf("ordered","bullet","check") && first.plain.isEmpty() && input == "\n" && removed == 0) {
        return before + first.copy(type = "text", checked = false) + after
    }
    // Preserve a surviving image as its own paragraph when splitting or merging adjacent text.
    val keepLeft = first.type == "image" && a.col > 0
    val keepRight = last.type == "image" && b.col == 0
    val left = if (keepLeft) before + first else before
    val right = if (keepRight) listOf(last) + after else after
    val prefix = first.runs.slice(0, a.col)
    val suffix = last.runs.slice(b.col, last.plain.length)
    var insert = input.replace("\r", "").replace("\uFFFC", "")
    if (keepLeft) insert = insert.removePrefix("\n")
    if (keepRight) insert = insert.removeSuffix("\n")
    if ((keepLeft || keepRight) && insert.isEmpty() && input != "\n" && prefix.isEmpty() && suffix.isEmpty()) return left + right
    val parts = insert.split('\n')
    val head = when {
        first.type != "image" && !(a.col == 0 && b.row > a.row && b.col == 0 && last.type != "image") -> first
        last.type != "image" -> last
        else -> Block()
    }
    val tailType = if (head.type in listOf("ordered", "bullet", "check")) head.type else "text"
    val replacement = parts.mapIndexed { index, part ->
        val base = when {
            index == 0 -> head
            index == parts.lastIndex && b.row != a.row && last != head && last.type != "image" -> last
            else -> Block(type = tailType)
        }
        val runs = buildList {
            if (index == 0) addAll(prefix)
            if (part.isNotEmpty()) add(style.copy(text = part))
            if (index == parts.lastIndex) addAll(suffix)
        }
        base.copy(runs = runs.compact())
    }
    return left + replacement + right
}
