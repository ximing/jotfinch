package plus.aimo.jotfinch

import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

private val markdownEscapes = Regex("""[\\`*_{}\[\]()#+.!|>~\-]""")
private fun String.markdownText() = replace("&", "&amp;").replace("<", "&lt;")
    .replace(markdownEscapes) { "\\" + it.value }

fun Note.markdown(paths: Map<String, String>): String {
    var index = 0
    return blocks.joinToString("\n\n", postfix = "\n") { block ->
        if (block.type != "ordered") index = 0
        val prefix = when (block.type) {
            "title" -> "# "
            "heading" -> "## "
            "check" -> if (block.checked) "- [x] " else "- [ ] "
            "ordered" -> (++index).toString() + ". "
            "bullet" -> "- "
            "image" -> "![图片](" + paths.getValue(requireNotNull(block.attachmentId)) + ")"
            else -> ""
        }
        prefix + block.runs.joinToString("") {
            val raw = it.text.markdownText()
            val styled = if (it.bold && raw.isNotBlank()) {
                raw.takeWhile(Char::isWhitespace) + "**" + raw.trim() + "**" + raw.takeLastWhile(Char::isWhitespace)
            } else raw
            when (it.size) { "l" -> "<big>$styled</big>"; "s" -> "<small>$styled</small>"; else -> styled }
        }
    }
}

fun String.archiveName() = replace(Regex("""[^\p{L}\p{N} _-]"""), "_").trim().take(52).ifBlank { "备忘" }

/** Build in private cache before opening a destination. A missing original always aborts the export. */
fun archive(out: OutputStream, ids: List<String>, read: (String) -> Note, original: (String) -> Pair<File, String>) {
    val paths = mutableMapOf<String, String>()
    ZipOutputStream(out.buffered()).use { zip ->
        for ((index, id) in ids.withIndex()) {
            val note = read(id)
            require(note.id == id)
            val name = (index + 1).toString().padStart(3, '0') + "-" + note.lines.firstOrNull().orEmpty().archiveName()
            note.blocks.mapNotNull { it.attachmentId }.forEach { key ->
                if (key !in paths) {
                    val (file, extension) = original(key)
                    require(extension in setOf("png", "jpg", "webp"))
                    val relative = "images/picture-" + (paths.size + 1) + "." + extension
                    zip.putNextEntry(ZipEntry(relative))
                    val size = file.length()
                    check(size > 0 && file.inputStream().use { it.copyTo(zip) } == size)
                    zip.closeEntry()
                    paths[key] = relative
                }
            }
            zip.putNextEntry(ZipEntry("$name.md"))
            zip.write(note.markdown(paths).toByteArray())
            zip.closeEntry()
        }
    }
}

class MissingPicture : IOException()

fun Workspace.makeArchive(directory: File, id: String?): File {
    val ids = if (id == null) dao.exportIds() else listOf(id)
    if (ids.isEmpty()) throw NoSuchElementException()
    val archive = File.createTempFile("notes-", ".zip", directory)
    try {
        archive(archive.outputStream(), ids, { Note.read(requireNotNull(dao.get(it)).body) }) {
            val image = file(it)
            val kind = image.mime() ?: throw MissingPicture()
            image to kind.suffix()
        }
        return archive
    } catch (e: Exception) {
        archive.delete()
        throw e
    }
}
