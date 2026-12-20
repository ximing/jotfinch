package plus.aimo.jotfinch

import androidx.room.Entity
import androidx.room.PrimaryKey

const val DEFAULT_FOLDER = "默认"
const val HIGHLIGHT = 0xffe8b807.toInt()
private val palette = intArrayOf(0xff6459ed.toInt(), 0xff3abfa9.toInt(), 0xff59b65a.toInt(),
    0xffed6347.toInt(), 0xffa954d7.toInt(), HIGHLIGHT)

fun folderColor(name: String): Int = if (name.isEmpty()) HIGHLIGHT else
    palette[name.toByteArray(Charsets.UTF_8).sumOf { it.toInt() and 255 } % palette.size]

fun folderError(name: String, existing: Collection<String>): String? = when {
    name.isBlank() -> "请输入文件夹名称"
    name.length > 60 || name.any(Char::isISOControl) -> "请使用 60 个字符以内的单行名称"
    name in setOf(DEFAULT_FOLDER, "全部备忘", "已置顶", "最近删除", "未分类") -> "这是系统保留的名称"
    existing.any { it.equals(name, ignoreCase = true) } -> "该文件夹已存在"
    else -> null
}

@Entity(tableName = "local_folders")
data class LocalFolder(@PrimaryKey val name: String)

/** Local projection of check paragraphs. Only the original note is synchronized. */
@Entity(tableName = "tasks", primaryKeys = ["noteId", "blockId"])
data class TaskIndex(val noteId: String, val blockId: String, val position: Int, val label: String, val checked: Boolean)

fun Note.taskIndex() = blocks.mapIndexedNotNull { index, block ->
    if (block.type != "check") return@mapIndexedNotNull null
    block.plain.trim().takeIf { it.isNotEmpty() }?.let {
        TaskIndex(id, block.id, index, it.take(160), block.checked)
    }
}

enum class Section(val label: String) {
    ALL("全部备忘"), PINNED("已置顶"), TRASH("最近删除")
}

data class LibraryFilter(
    val section: Section = Section.ALL,
    val folder: String? = null,
    val tasks: Boolean = false,
    val query: String = ""
) {
    val trash get() = section == Section.TRASH
    val pinned get() = section == Section.PINNED
    val title get() = folder?.ifEmpty { DEFAULT_FOLDER } ?: if (tasks && section == Section.ALL) "全部待办" else section.label
}

data class FolderCount(val folder: String, val total: Int, val pins: Int)
data class Library(
    val rows: List<Preview>,
    val folders: Map<String, Int>,
    val pinned: Int,
    val deleted: Int
) {
    val total get() = folders.values.sum()
}
