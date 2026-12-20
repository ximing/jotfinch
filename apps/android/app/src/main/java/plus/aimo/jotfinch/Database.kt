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
    val updatedAt: Long, val pinned: Boolean, val pending: Boolean, val blocked: Boolean,
    val hasChecks: Boolean, val blockId: String?, val checked: Boolean)

@Entity(tableName = "note_history", indices = [Index("noteId")])
data class SnapshotEntry(
    @PrimaryKey(autoGenerate = true) val key: Long = 0,
    val noteId: String, val savedAt: Long, val title: String, val body: String
)
data class VersionLabel(val key: Long, val savedAt: Long, val title: String)

@Dao
abstract class NotesDao {
    @Query("SELECT * FROM notes WHERE id = :id") abstract fun get(id: String): Record?
    @Query("SELECT id FROM notes WHERE deleted=0 ORDER BY updatedAt DESC, id")
    abstract fun exportIds(): List<String>
    @Query("SELECT * FROM note_history WHERE noteId=:noteId AND `key`=:key")
    abstract fun version(noteId: String, key: Long): SnapshotEntry?
    @Query("SELECT `key`, savedAt, title FROM note_history WHERE noteId=:noteId ORDER BY `key` DESC LIMIT 20")
    abstract fun versions(noteId: String): List<VersionLabel>
    @Query("SELECT savedAt FROM note_history WHERE noteId=:id ORDER BY `key` DESC LIMIT 1")
    protected abstract fun lastVersion(id: String): Long?
    @Insert protected abstract fun snapshot(entry: SnapshotEntry)
    @Query("""DELETE FROM note_history WHERE noteId=:id AND `key` NOT IN
        (SELECT `key` FROM note_history WHERE noteId=:id ORDER BY `key` DESC LIMIT 20)""")
    protected abstract fun trimHistory(id: String)

    private fun remember(record: Record, force: Boolean) {
        val now = System.currentTimeMillis()
        if (!force) {
            // A new draft's first keystroke is not a useful checkpoint.
            if (record.base == null && record.words.length < 4) return
            if (lastVersion(record.id)?.let { now - it in 0 until 60_000L } == true) return
        }
        snapshot(SnapshotEntry(noteId = record.id, savedAt = now, title = record.title, body = record.body))
        trimHistory(record.id)
    }

    @Transaction
    open fun restore(id: String, key: Long): Note? {
        val old = get(id)?.takeUnless { it.deleted } ?: return null
        val saved = version(id, key) ?: return null
        val current = Note.read(old.body)
        val restored = Note.read(saved.body)
        require(restored.id == id)
        // Restore the content against the current server version. The account, folder and pin stay put.
        val update = current.copy(blocks = restored.blocks, updatedAt = System.currentTimeMillis())
        if (current.blocks != update.blocks) {
            remember(old, true)
            put(Record.make(update, old.base, true, old.flight), update)
            queueImages(update)
        }
        return update
    }

    @Transaction
    open fun moveBatch(ids: List<String>, folder: String): Int {
        require(folder.isEmpty() || folder in folders())
        var moved = 0
        for (id in ids.distinct()) {
            val stored = get(id)?.takeUnless { it.deleted || it.folder == folder } ?: continue
            val note = Note.read(stored.body)
            save(note, note.copy(folder = folder, updatedAt = System.currentTimeMillis()))
            moved++
        }
        return moved
    }

    @Transaction
    open fun acceptShare(targetId: String?, folder: String, blocks: List<Block>, uploads: List<Media>): Note {
        require(blocks.isNotEmpty() && (folder.isEmpty() || folder in folders()))
        val base = if (targetId == null) Note(folder = folder, blocks = emptyList()) else {
            val existing = get(targetId)?.takeUnless { it.deleted || it.folder != folder }
            Note.read(requireNotNull(existing).body)
        }
        require(base.blocks.size + blocks.size <= 20_000)
        val next = base.copy(blocks = base.blocks + blocks, updatedAt = System.currentTimeMillis())
        uploads.forEach { queue(it) }
        return save(base, next, true)
    }

    @Insert(onConflict = OnConflictStrategy.REPLACE) protected abstract fun putRecord(record: Record)
    @Insert protected abstract fun putTasks(tasks: List<TaskIndex>)
    @Query("DELETE FROM tasks WHERE noteId=:id") protected abstract fun removeTasks(id: String)

    private fun put(record: Record, note: Note) {
        putRecord(record)
        removeTasks(note.id)
        val tasks = note.taskIndex()
        if (tasks.isNotEmpty()) putTasks(tasks)
    }

    @Query("""SELECT name FROM local_folders UNION SELECT folder FROM notes
        WHERE deleted=0 AND folder!='' ORDER BY 1""")
    abstract fun folders(): List<String>
    @Insert(onConflict = OnConflictStrategy.IGNORE) protected abstract fun keep(folder: LocalFolder)
    @Query("DELETE FROM local_folders WHERE name=:name") protected abstract fun forget(name: String)
    @Query("SELECT id FROM notes WHERE deleted=0 AND folder=:name")
    protected abstract fun members(name: String): List<String>
    @Query("""SELECT folder, count(*) AS total, sum(pinned) AS pins FROM notes
        WHERE deleted=0 GROUP BY folder""")
    protected abstract fun counts(): List<FolderCount>
    @Query("SELECT count(*) FROM notes WHERE deleted=1")
    protected abstract fun deletedCount(): Int

    @Transaction
    open fun editFolder(previous: String?, name: String): String? {
        val names = folders()
        if (previous != null && previous !in names) return "该文件夹已不存在"
        folderError(name, names)?.let { return it }
        keep(LocalFolder(name))
        if (previous != null) {
            val now = System.currentTimeMillis()
            for (id in members(previous)) {
                val old = Note.read(requireNotNull(get(id)).body)
                save(old, old.copy(folder = name, updatedAt = now))
            }
            forget(previous)
        }
        return null
    }

    @Query("""SELECT id, title,
        CASE WHEN length(:query)>0 AND instr(lower(words),lower(:query))>0
            THEN replace(substr(words,max(1,instr(lower(words),lower(:query))-12),140),char(10),'  ')
            WHEN length(:query)>0 THEN folder ELSE preview END AS preview,
        folder, updatedAt, pinned, pending, blocked,
        EXISTS(SELECT 1 FROM tasks WHERE noteId=notes.id) AS hasChecks, NULL AS blockId, 0 AS checked
        FROM notes WHERE deleted=:trash AND (:groupName IS NULL OR folder=:groupName)
        AND (:pinnedOnly=0 OR pinned=1)
        AND (instr(lower(words),lower(:query))>0 OR instr(lower(folder),lower(:query))>0)
        ORDER BY pinned DESC, updatedAt DESC, id""")
    abstract fun list(trash: Boolean, groupName: String?, query: String, pinnedOnly: Boolean = false): List<Preview>

    @Query("""SELECT n.id, t.label AS title, n.title AS preview, folder, updatedAt, pinned, pending, blocked,
        1 AS hasChecks, t.blockId, t.checked FROM tasks AS t JOIN notes AS n ON t.noteId=n.id
        WHERE n.deleted=0 AND (:groupName IS NULL OR folder=:groupName) AND (:pinnedOnly=0 OR pinned=1)
        AND (instr(lower(t.label),lower(:query))>0 OR instr(lower(n.title),lower(:query))>0
            OR instr(lower(n.folder),lower(:query))>0)
        ORDER BY t.checked, n.pinned DESC, n.updatedAt DESC, n.id, t.position""")
    protected abstract fun tasks(groupName: String?, query: String, pinnedOnly: Boolean): List<Preview>

    @Transaction
    open fun library(filter: LibraryFilter): Library {
        val counters = counts()
        val folders = linkedMapOf("" to 0)
        folders().forEach { folders[it] = 0 }
        counters.forEach { folders[it.folder] = it.total }
        val needle = filter.query.trim()
        val rows = if (filter.tasks && !filter.trash) tasks(filter.folder, needle, filter.pinned)
            else list(filter.trash, filter.folder, needle, filter.pinned)
        return Library(rows, folders, counters.sumOf { it.pins }, deletedCount())
    }

    // Fetch by stable paragraph ID inside the write transaction. Never overwrite a concurrent edit.
    @Transaction
    open fun checkTask(id: String, blockId: String, checked: Boolean): Boolean {
        val note = get(id)?.takeUnless { it.deleted }?.let { Note.read(it.body) } ?: return false
        val block = note.blocks.firstOrNull { it.id == blockId && it.type == "check" } ?: return false
        if (block.checked != checked) {
            val blocks = note.blocks.map { if (it.id == blockId) it.copy(checked = checked) else it }
            save(note, note.copy(updatedAt = System.currentTimeMillis(), blocks = blocks))
        }
        return true
    }

    @Query("SELECT id FROM notes WHERE pending=1 AND blocked=0 ORDER BY updatedAt LIMIT 100")
    abstract fun dirty(): List<String>

    @Query("SELECT EXISTS(SELECT 1 FROM notes WHERE blocked=1)")
    abstract fun hasBlocked(): Boolean

    @Transaction
    open fun reject(id: String, payload: String) {
        val row = get(id)?.takeIf { it.flight == payload } ?: return
        // Only pause this exact draft. A newer edit is already eligible for a fresh operation.
        val wasEdited = Note.parse(JSONObject(payload).getJSONObject("note")) != Note.read(row.body)
        putRecord(row.copy(flight = null, blocked = !wasEdited))
    }

    @Query("SELECT seq FROM watermark WHERE id=1") abstract fun cursor(): Long?
    @Insert(onConflict = OnConflictStrategy.REPLACE) abstract fun mark(value: Watermark)
    @Insert(onConflict = OnConflictStrategy.REPLACE) abstract fun queue(media: Media)
    @Insert(onConflict = OnConflictStrategy.IGNORE) abstract fun want(media: Media)
    @Query("SELECT * FROM media") abstract fun media(): List<Media>
    @Query("DELETE FROM media WHERE id=:id") abstract fun complete(id: String)

    // An editor may still have an old view when the pull transaction commits.
    @Transaction
    open fun save(previous: Note, edited: Note, checkpoint: Boolean = false): Note {
        val old = get(edited.id)
        val stored = old?.let { Note.read(it.body) }
        val next = when {
            stored == null -> edited
            stored.sameContent(previous) -> edited.copy(rev = stored.rev)
            else -> rebase(previous, edited, stored) ?: edited.conflict()
        }
        if (next.id == edited.id) {
            if (old != null && stored != null && (stored.blocks != next.blocks || !stored.deleted && next.deleted)) {
                remember(old, checkpoint || stored.needsBackup(next))
            }
            // Moving the final member out of a synced folder must leave a usable empty folder here.
            if (stored != null && !stored.deleted && stored.folder.isNotEmpty() &&
                (next.folder != stored.folder || next.deleted)) keep(LocalFolder(stored.folder))
            put(Record.make(next, old?.base, true, old?.flight), next)
        } else put(Record.make(next, null), next)
        return next
    }

    @Transaction
    open fun prepare(id: String): String? {
        val row = get(id)?.takeIf { it.pending && !it.blocked } ?: return null
        val payload = row.freeze()
        if (row.flight == null) putRecord(row.copy(flight = payload))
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
        if (next != null && next.blocks != current.blocks) remember(row, false)
        if (next == null) {
            val fork = current.conflict()
            put(Record.clean(remote), remote)
            put(Record.make(fork, null), fork)
            return fork.id
        }
        put(if (remote.sameContent(next)) Record.clean(remote) else Record.make(next, remote.json().toString()), next)
        return null
    }

    @Transaction
    open fun pull(notes: List<Note>, seq: Long): Boolean {
        require(seq >= (cursor() ?: 0L))
        var changed = false
        for (note in notes) {
            val old = get(note.id)
            if (old != null && (old.pending || Note.read(old.body).rev >= note.rev)) continue
            if (old != null) {
                val before = Note.read(old.body)
                if (before.blocks != note.blocks || !before.deleted && note.deleted) remember(old, before.needsBackup(note))
            }
            put(Record.clean(note), note)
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

@Database(entities = [Record::class, Media::class, Watermark::class, LocalFolder::class, TaskIndex::class, SnapshotEntry::class], version = 4, exportSchema = false)
abstract class FinchDatabase : RoomDatabase() {
    abstract fun notes(): NotesDao
    companion object {
        val addHistory = object : androidx.room.migration.Migration(3, 4) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                db.execSQL("""CREATE TABLE note_history (`key` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
                    noteId TEXT NOT NULL, savedAt INTEGER NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL)""")
                db.execSQL("CREATE INDEX index_note_history_noteId ON note_history (noteId)")
            }
        }
        val addLibrary = object : androidx.room.migration.Migration(2, 3) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE local_folders (name TEXT NOT NULL PRIMARY KEY)")
                db.execSQL("""CREATE TABLE tasks (noteId TEXT NOT NULL, blockId TEXT NOT NULL,
                    position INTEGER NOT NULL, label TEXT NOT NULL, checked INTEGER NOT NULL,
                    PRIMARY KEY(noteId, blockId))""")
                db.query("""SELECT body FROM notes WHERE instr(body, '"check"') > 0""").use { cursor ->
                    while (cursor.moveToNext()) {
                        for (task in Note.read(cursor.getString(0)).taskIndex()) {
                            db.execSQL("INSERT INTO tasks VALUES(?, ?, ?, ?, ?)", arrayOf(
                                task.noteId, task.blockId, task.position, task.label, if (task.checked) 1 else 0
                            ))
                        }
                    }
                }
            }
        }
        val addBlockedFlag = object : androidx.room.migration.Migration(1, 2) {
            override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE notes ADD COLUMN blocked INTEGER NOT NULL DEFAULT 0")
            }
        }
    }
}
