package plus.aimo.jotfinch

import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipInputStream
import org.junit.Assert.*
import org.junit.Test

class ArchiveTest {
    @Test fun imagesAreDeduplicatedAndNoInternalFieldsLeak() {
        val file = File.createTempFile("jf-test", ".png")
        file.writeBytes(byteArrayOf(0, 2, 4, 3))
        try {
            val image = uid()
            val original = Note(folder = "不导出分类", blocks = listOf(
                Block(type = "title", runs = listOf(Run("../../图文"))),
                Block(runs = listOf(Run(" 出发前 ", true, "l"), Run("原文", size = "s"))),
                Block(type = "check", checked = true, runs = listOf(Run("一项"))),
                Block(type = "image", attachmentId = image)))
            val notes = listOf(original, original.copy(id = uid())).associateBy { it.id }
            val bytes = ByteArrayOutputStream()
            archive(bytes, notes.keys.toList(), notes::getValue) { file to "png" }
            val found = mutableMapOf<String, ByteArray>()
            ZipInputStream(bytes.toByteArray().inputStream()).use { zip ->
                while (true) {
                    val entry = zip.nextEntry ?: break
                    found[entry.name] = zip.readBytes()
                }
            }
            assertEquals(3, found.size)
            assertTrue(found.keys.none { it.startsWith("/") || ".." in it || it.endsWith(".json") || image in it })
            assertArrayEquals(file.readBytes(), found["images/picture-1.png"])
            val markdown = found.filterKeys { it.endsWith(".md") }
            assertEquals(2, markdown.size)
            markdown.values.forEach {
                val text = it.decodeToString()
                assertTrue("<big> **出发前** </big><small>原文</small>" in text)
                assertTrue("- [x] 一项" in text)
                assertTrue("![图片](images/picture-1.png)" in text)
                assertFalse("不导出分类" in text || image in text)
            }
            assertTrue(runCatching {
                archive(ByteArrayOutputStream(), notes.keys.toList(), notes::getValue) { throw MissingPicture() }
            }.exceptionOrNull() is MissingPicture)
        } finally { file.delete() }
    }

    @Test fun backupTriggers() {
        val original = Note(blocks = listOf(Block(runs = listOf(Run("曾经的想法")))))
        val photo = Block(type = "image", attachmentId = uid())
        assertTrue(original.copy(blocks = original.blocks + photo).needsBackup(original))
        assertTrue(original.needsBackup(original.copy(deleted = true)))
        fun edited(text: String) = original.copy(blocks = listOf(original.blocks.first().copy(runs = listOf(Run(text)))))
        assertTrue(original.needsBackup(edited("另一段内容")))
        assertTrue(original.needsBackup(edited("")))
        assertFalse(original.needsBackup(edited("曾经的想法。")))
        assertFalse(original.needsBackup(edited("曾经的想")))
    }
}
