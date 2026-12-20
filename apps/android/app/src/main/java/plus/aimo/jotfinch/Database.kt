package plus.aimo.jotfinch

import androidx.room.*
import org.json.JSONObject

@Entity(tableName = "notes")
data class Record(
    @PrimaryKey val id: String,
    val body: String,
    val base: String?,
    val pending: Boolean,
    val flight: String?,
    val folder: String,
    val pinned: Boolean,
    val deleted: Boolean,
    val updatedAt: Long,
    val title: String,
    val preview: String,
    val words: String,
    @ColumnInfo(defaultValue = "0") val blocked: Boolean = false
) {
    companion object {
        fun make(note: Note, base: String?, pending: Boolean = true, flight: String? = null): Record {
            val lines = note.lines
            return Record(note.id, note.json().toString(), base, pending, flight, note.folder,
                note.pinned, note.deleted, note.updatedAt, lines.firstOrNull()?.take(100) ?: "无标题",
                lines.drop(1).take(3).joinToString("  ").take(100), lines.joinToString("\n"))
        }
        fun clean(note: Note) = make(note, note.json().toString(), false)
    }
    fun freeze() = flight ?: JSONObject().put("opId", uid()).put("note", JSONObject(body))
        .apply { if (base != null) put("base", JSONObject(base)) }.toString()
}

@Entity(tableName = "media")
data class Media(@PrimaryKey val id: String, val mime: String, val upload: Boolean)
@Entity(tableName = "watermark")
data class Watermark(@PrimaryKey val id: Int = 1, val seq: Long)
data class Preview(val id: String, val title: String, val preview: String, val folder: String,
    val updatedAt: Long, val pinned: Boolean, val pending: Boolean, val blocked: Boolean)

@Dao
abstract class NotesDao {
    @Query("SELECT * FROM notes WHERE id = :id") abstract fun get(id: String): Record?
    @Insert(onConflict = OnConflictStrategy.REPLACE) abstract fun put(record: Record)
    @Query("SELECT DISTINCT folder FROM notes WHERE deleted = 0 AND folder != '' ORDER BY folder")
    abstract fun folders(): List<String>
    @Query("""SELECT id, title, preview, folder, updatedAt, pinned, pending, blocked FROM notes
        WHERE deleted=:trash AND (:groupName IS NULL OR folder=:groupName)
        AND (instr(lower(words),lower(:query))>0 OR instr(lower(folder),lower(:query))>0)
        ORDER BY pinned DESC, updatedAt DESC, id""")
    abstract fun list(trash: Boolean, groupName: String?, query: String): List<Preview>
    @Query("SELECT id FROM notes WHERE pending=1 AND blocked=0 ORDER BY updatedAt LIMIT 100")
    abstract fun dirty(): List<String>

    @Query("SELECT EXISTS(SELECT 1 FROM notes WHERE blocked=1)")
    abstract fun hasBlocked(): Boolean

    @Transaction
    open fun reject(id: String, payload: String) {
        val row = get(id)?.takeIf { it.flight == payload } ?: return
        // Only pause this exact draft. A newer edit is already eligible for a fresh operation.
        val wasEdited = Note.parse(JSONObject(payload).getJSONObject("note")) != Note.read(row.body)
        put(row.copy(flight = null, blocked = !wasEdited))
    }

    @Query("SELECT seq FROM watermark WHERE id=1") abstract fun cursor(): Long?
    @Insert(onConflict = OnConflictStrategy.REPLACE) abstract fun mark(value: Watermark)
    @Insert(onConflict = OnConflictStrategy.REPLACE) abstract fun queue(media: Media)
    @Insert(onConflict = OnConflictStrategy.IGNORE) abstract fun want(media: Media)
    @Query("SELECT * FROM media") abstract fun media(): List<Media>
    @Query("DELETE FROM media WHERE id=:id") abstract fun complete(id: String)

    // An editor may still have an old view when the pull transaction commits.
    @Transaction
    open fun save(previous: Note, edited: Note): Note {
        val old = get(edited.id)
        val stored = old?.let { Note.read(it.body) }
        val next = when {
            stored == null -> edited
            stored.sameContent(previous) -> edited.copy(rev = stored.rev)
            else -> rebase(previous, edited, stored) ?: edited.conflict()
        }
        if (next.id == edited.id) put(Record.make(next, old?.base, true, old?.flight))
        else put(Record.make(next, null))
        return next
    }

    @Transaction
    open fun prepare(id: String): String? {
        val row = get(id)?.takeIf { it.pending && !it.blocked } ?: return null
        val payload = row.freeze()
        if (row.flight == null) put(row.copy(flight = payload))
        return payload
    }

    @Transaction
    open fun ack(id: String, payload: String, remote: Note, conflict: Boolean): String? {
        require(remote.id == id)
        val row = get(id)?.takeIf { it.flight == payload } ?: return null
        val current = Note.read(row.body)
        val sent = Note.parse(JSONObject(payload).getJSONObject("note"))
        val next = if (conflict) null else rebase(sent, current, remote)
        queueImages(remote)
        if (next == null) {
            val fork = current.conflict()
            put(Record.clean(remote))
            put(Record.make(fork, null))
            return fork.id
        }
        put(if (remote.sameContent(next)) Record.clean(remote) else Record.make(next, remote.json().toString()))
        return null
    }

    @Transaction
    open fun pull(notes: List<Note>, seq: Long): Boolean {
        require(seq >= (cursor() ?: 0L))
        var changed = false
        for (note in notes) {
            val old = get(note.id)
            if (old != null && (old.pending || Note.read(old.body).rev >= note.rev)) continue
            put(Record.clean(note))
            queueImages(note)
            changed = true
        }
        if (cursor() != seq) mark(Watermark(seq = seq))
        return changed
    }

    private fun queueImages(note: Note) {
        if (!note.deleted) note.blocks.mapNotNull { it.attachmentId }.forEach { want(Media(it, "", false)) }
    }
}

@Database(entities = [Record::class, Media::class, Watermark::class], version = 2, exportSchema = false)
abstract class FinchDatabase : RoomDatabase() {
    abstract fun notes(): NotesDao
    companion object {
        val addBlockedFlag = object : androidx.room.migration.Migration(1, 2) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE notes ADD COLUMN blocked INTEGER NOT NULL DEFAULT 0")
            }
        }
    }
}
