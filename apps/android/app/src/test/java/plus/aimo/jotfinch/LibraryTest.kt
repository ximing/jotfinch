package plus.aimo.jotfinch

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class LibraryTest {
    @Test fun sharedRichNoteRoundTrip() {
        val source = requireNotNull(javaClass.getResourceAsStream("/rich-note.json"))
            .bufferedReader(Charsets.UTF_8).use { it.readText() }
        val raw = JSONObject(source)
        val note = Note.read(source)
        assertEquals("5f34f680-a32b-48b3-9316-000000000001", note.id)
        assertEquals(5L, note.rev)
        assertEquals(1797660000123L, note.updatedAt)
        assertEquals("周末计划", note.folder)
        assertTrue(note.pinned && !note.deleted)
        val blocks = note.blocks
        assertEquals((2..10).map { "5f34f680-a32b-48b3-9316-" + it.toString().padStart(12, '0') }, blocks.map { it.id })
        assertEquals(listOf("title","heading","text","bullet","ordered","check","check","image","text"),
            blocks.map { it.type })
        assertEquals("沿河骑行 🚲", blocks.first().plain)
        assertEquals(listOf(Run("早上 "), Run("八点半", true, "l"), Run(" 在桥下集合", size = "s")), blocks[2].runs)
        assertEquals("5f34f680-a32b-48b3-9316-000000000011", blocks[7].attachmentId)
        assertTrue(blocks[7].runs.isEmpty() && blocks.last().runs.isEmpty())
        assertTrue(blocks[5].checked && blocks[5].runs.single().bold)
        assertFalse(blocks[6].checked)
        assertEquals(listOf(blocks[5].id, blocks[6].id), note.taskIndex().map { it.blockId })
        assertEquals(raw.toMap(), note.json().toString().let { JSONObject(it).toMap() })

        fun toggle(n: Note) = n.copy(blocks = n.blocks.map {
            if (it.id == blocks[6].id) it.copy(checked = !it.checked) else it
        })
        val checked = Note.read(toggle(note).json().toString())
        assertTrue(checked.blocks[6].checked)
        assertEquals(raw.toMap(), toggle(checked).json().toString().let { JSONObject(it).toMap() })
        val from = blocks.start(2) + blocks[2].runs.first().text.length
        val to = from + blocks[2].runs[1].text.length
        val edited = note.copy(blocks = blocks.format(from, to) { it.copy(bold = false, size = "m") })
        val restored = Note.read(edited.json().toString()).blocks.format(from, to) { it.copy(bold = true, size = "l") }
        assertEquals(raw.toMap(), note.copy(blocks = restored).json().toString().let { JSONObject(it).toMap() })
    }

    @Test fun folderRulesAndColors() {
        assertEquals(0xffe8b807.toInt(), folderColor(""))
        assertEquals(0xff3abfa9.toInt(), folderColor("a"))
        val name = "春天 🌿"
        val sum = name.toByteArray().sumOf { it.toInt() and 255 }
        assertEquals(listOf(0x6459ed, 0x3abfa9, 0x59b65a, 0xed6347, 0xa954d7, 0xe8b807)[sum % 6],
            folderColor(name) and 0xffffff)
        listOf("", "  ", "默认", "全部备忘", "已置顶", "最近删除", "未分类", "A", "a", "b".repeat(61))
            .forEach { assertNotNull(folderError(it, listOf("a"))) }
        assertNull(folderError(name, emptyList()))
    }

    @Test fun emptyChecksAndOtherParagraphsAreNotTasks() {
        val item = Block(type = "check", runs = listOf(Run("丰富"), Run("格式", true, "l")))
        val note = Note(blocks = listOf(Block(type = "check"), Block(type = "bullet"), item))
        assertEquals(listOf(TaskIndex(note.id, item.id, 2, "丰富格式", false)), note.taskIndex())
    }
}
