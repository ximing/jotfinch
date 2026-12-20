package plus.aimo.jotfinch

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ModelTest {
    private val title=Block(type="title",runs=listOf(Run("食材🍲")))
    private val egg=Block(type="check",runs=listOf(Run("鸡蛋")))
    private val milk=Block(type="check",runs=listOf(Run("牛奶",bold=true)))
    private val note=Note(rev=5,blocks=listOf(title,egg,milk))

    @Test fun contract() {
        val image=Block(type="image",attachmentId=uid())
        val source=note.copy(blocks=note.blocks+image)
        assertEquals(source, Note.read(source.json().toString()))
        assertFalse(title.json().has("attachmentId"))
        val sent=Record.make(source,note.json().toString())
        val frozen=sent.freeze()
        assertEquals(frozen, sent.copy(flight=frozen).freeze())
        assertEquals(note, Note.parse(JSONObject(frozen).getJSONObject("base")))
        assertFalse(JSONObject(Record.make(source.copy(rev=0),null).freeze()).has("base"))
    }

    @Test fun splitContinueAndExit() {
        val text=listOf(title).replace(title.plain.length,0,"\n")
        assertEquals(listOf("title","text"), text.map { it.type })
        val continued=note.blocks.replace(note.blocks.flat().length,0,"\n")
        assertEquals("check",continued.last().type)
        val exit=continued.replace(continued.flat().length,0,"\n")
        assertEquals("text",exit.last().type)
        assertEquals(continued.last().id,exit.last().id)
        assertEquals(4,exit.size)
        assertEquals(note.blocks,exit.dropLast(1))
    }

    @Test fun editsPreserveStylesAndBlockIds() {
        val before=note.blocks
        val offset=before.start(2)
        val styled=before.format(offset,offset+1) { it.copy(size="l") }
        assertEquals(milk.id,styled.last().id)
        assertEquals(listOf(Run("牛",true,"l"),Run("奶",true)),styled.last().runs)
        assertEquals(before,styled.format(offset,offset+2) { it.copy(size="m") })
        val edit=before.replace(offset,0,"有机")
        assertEquals(listOf(Run("有机牛奶",true)),edit.last().runs)
        assertEquals(before,edit.replace(offset,2,""))
    }

    @Test fun preserveBothOnConcurrentInput() {
        val local=note.copy(blocks=note.blocks + Block(type="check",runs=listOf(Run("咖啡"))))
        val server=note.copy(rev=6,blocks=listOf(title,egg.copy(checked=true),milk))
        val next=requireNotNull(rebase(note,local,server))
        assertEquals(6L,next.rev)
        assertTrue(next.blocks[1].checked)
        assertTrue(next.blocks[2].runs.single().bold)
        assertEquals("咖啡",next.blocks.last().plain)
        val edit=note.copy(blocks=listOf(title,egg.copy(runs=listOf(Run("六个"))),milk))
        assertTrue(requireNotNull(rebase(note,edit,server)).blocks[1].checked)
        assertNull(rebase(note,edit,server.copy(blocks=listOf(title,egg.copy(runs=listOf(Run("四个"))),milk))))
        assertNull(rebase(note,local,note.copy(deleted=true)))
        val copy=local.conflict()
        assertNotEquals(copy.id,local.id)
        assertTrue(copy.lines.first().startsWith("冲突副本 · "))
        assertFalse(copy.deleted)
        assertEquals(0L,copy.rev)
    }

    @Test fun imagesAreDistinctParagraphs() {
        val image=Block(type="image",attachmentId=uid())
        val data=listOf(title,image,milk)
        assertEquals("食材🍲\n\uFFFC\n牛奶", data.flat())
        assertEquals(milk.id, data.replace(data.start(2),0,"一瓶").last().id)
        assertEquals("食材🍲\n\n牛奶",data.replace(data.start(1),1,"").flat())
        assertEquals(1,data.replace(data.start(1)+1,0,"文字").count { it.attachmentId==image.attachmentId })
    }

    @Test fun settingsRequireSecureServerRoot() {
        assertTrue(validRoot("https://example.org"))
        assertTrue(validRoot("http://127.0.0.1:3824"))
        assertTrue(validRoot("http://localhost:3000"))
        listOf("http://example.org","https://example.org/api","https://key@other.net",
            "https://example.org?secret","https://example.org#fragment").forEach { assertFalse(validRoot(it)) }
    }
}
