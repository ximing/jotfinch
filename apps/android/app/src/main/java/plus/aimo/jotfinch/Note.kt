package plus.aimo.jotfinch

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

fun uid(): String = UUID.randomUUID().toString()
private fun String.asId() = apply { require(UUID.fromString(this).toString() == this) }
private fun <T> JSONArray.objects(read: (JSONObject) -> T) = List(length()) { read(getJSONObject(it)) }
private fun <T> List<T>.array(write: (T) -> JSONObject) = JSONArray().also { a -> forEach { a.put(write(it)) } }

data class Run(val text: String, val bold: Boolean = false, val size: String = "m") {
    fun json(): JSONObject = JSONObject().put("text", text).put("bold", bold).put("size", size)
    companion object {
        fun parse(o: JSONObject) = Run(o.getString("text"), o.getBoolean("bold"), o.getString("size"))
            .also { require(it.size in listOf("s", "m", "l") && '\n' !in it.text) }
    }
}

data class Block(
    val id: String = uid(),
    val type: String = "text",
    val checked: Boolean = false,
    val runs: List<Run> = emptyList(),
    val attachmentId: String? = null
) {
    val plain get() = if (type == "image") "\uFFFC" else runs.joinToString("") { it.text }
    fun json() = JSONObject().put("id", id).put("type", type).put("checked", checked)
        .put("runs", runs.array(Run::json)).also { if (attachmentId != null) it.put("attachmentId", attachmentId) }
    companion object {
        val kinds = setOf("title", "heading", "text", "ordered", "bullet", "check", "image")
        fun parse(o: JSONObject): Block {
            val type = o.getString("type")
            require(type in kinds)
            return Block(o.getString("id").asId(), type, o.getBoolean("checked"),
                o.getJSONArray("runs").objects(Run::parse), if (type == "image") o.getString("attachmentId").asId() else null)
        }
    }
}

data class Note(
    val id: String = uid(), val rev: Long = 0, val updatedAt: Long = System.currentTimeMillis(),
    val folder: String = "", val pinned: Boolean = false, val deleted: Boolean = false,
    val blocks: List<Block> = listOf(Block(type = "title"))
) {
    val empty get() = blocks.all { it.plain.isBlank() }
    val lines get() = blocks.map { if (it.type == "image") "图片" else it.plain.trim() }.filter { it.isNotEmpty() }
    fun json() = JSONObject().put("id", id).put("rev", rev).put("updatedAt", updatedAt)
        .put("folder", folder).put("pinned", pinned).put("deleted", deleted).put("blocks", blocks.array(Block::json))
    fun sameContent(other: Note) = copy(updatedAt = other.updatedAt, rev = other.rev) == other
    fun conflict(): Note {
        val prefix = Run("冲突副本 · ")
        val first = blocks.first()
        val tagged = if (first.type == "image") listOf(Block(type = "title", runs = listOf(prefix))) + blocks
            else listOf(first.copy(runs = listOf(prefix) + first.runs)) + blocks.drop(1)
        return copy(id = uid(), rev = 0, updatedAt = System.currentTimeMillis(), deleted = false, blocks = tagged)
    }
    companion object {
        fun parse(o: JSONObject): Note {
            val blocks = o.getJSONArray("blocks").objects(Block::parse)
            require(blocks.isNotEmpty() && blocks.distinctBy { it.id }.size == blocks.size)
            return Note(o.getString("id").asId(), o.getLong("rev"), o.getLong("updatedAt"),
                o.getString("folder"), o.getBoolean("pinned"), o.getBoolean("deleted"), blocks)
        }
        fun read(json: String) = parse(JSONObject(json))
    }
}

/**
 * A server acknowledgement can contain merged edits. Reapply only the fields that changed
 * while the upload was in flight. Two incompatible structural edits require a visible copy.
 */
fun rebase(sent: Note, local: Note, remote: Note): Note? {
    if (sent.sameContent(local)) return remote
    if (sent.sameContent(remote)) return local.copy(rev = remote.rev)
    if (remote.deleted != sent.deleted && remote.deleted != local.deleted) return null
    if (local.deleted != sent.deleted && remote.deleted != local.deleted) return null
    fun <T> pick(old: T, a: T, b: T): T? = when {
        a == old -> b
        b == old || a == b -> a
        else -> null
    }
    val ordering = pick(sent.blocks.map { it.id }, local.blocks.map { it.id }, remote.blocks.map { it.id }) ?: return null
    val originals = sent.blocks.associateBy { it.id }
    val current = local.blocks.associateBy { it.id }
    val synced = remote.blocks.associateBy { it.id }
    for ((id, old) in originals) if (id !in ordering && (current[id] ?: synced[id] ?: old) != old) return null
    val merged = ordering.map { id ->
        val old = originals[id]
        val a = current[id]
        val b = synced[id]
        if (old == null) return@map a ?: b ?: return null
        if (a == null || b == null) return null
        if (a == old) return@map b
        if (b == old || a == b) return@map a
        if (a.type != b.type || a.type != old.type || a.type == "image") return null
        a.copy(checked = pick(old.checked, a.checked, b.checked) ?: return null,
            runs = pick(old.runs, a.runs, b.runs) ?: return null)
    }
    return local.copy(rev = remote.rev,
        folder = pick(sent.folder, local.folder, remote.folder) ?: return null,
        pinned = pick(sent.pinned, local.pinned, remote.pinned) ?: return null,
        blocks = merged)
}

/** A destructive edit starts a new local checkpoint even inside a burst of typing. */
fun Note.needsBackup(next: Note): Boolean {
    if (!deleted && next.deleted) return true
    val newer = next.blocks.associateBy { it.id }
    for (line in blocks) {
        val after = newer[line.id]
        if (line.attachmentId != null && line.attachmentId != after?.attachmentId) return true
        val a = line.plain
        val b = after?.plain.orEmpty()
        if (a.isEmpty() || a == b) continue
        if (after == null || b.isEmpty()) return true
        val prefix = a.commonPrefixWith(b).length
        val suffix = a.commonSuffixWith(b).length
        if (a.length - prefix - suffix >= 2) return true
    }
    return false
}
