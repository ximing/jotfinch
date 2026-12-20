package plus.aimo.jotfinch

import android.content.Context
import androidx.room.Room
import java.io.File

/**
 * All I/O holds one of these immutable bindings for its entire lifetime. Never fetch a
 * "current" database or bearer after dispatching an operation to a background thread.
 */
class Workspace(context: Context, val account: Account?, val session: Session?) {
    val id = account?.scope ?: "local"
    private val pictures = if (account == null) context.filesDir else File(context.filesDir,"media-$id")
    private val database = if (account == null) "notes.db" else "notes-$id.db"
    private val room = Room.databaseBuilder(context,FinchDatabase::class.java,database)
        .addMigrations(FinchDatabase.addBlockedFlag, FinchDatabase.addLibrary, FinchDatabase.addHistory).build()
    val dao = room.notes()
    init {
        require(session == null || session.account.scope == account?.scope)
        check(pictures.isDirectory || pictures.mkdirs())
    }

    @Volatile var network: Connection? = session?.connection()
        private set
    @Volatile var verified = false

    fun file(attachmentId: String): File {
        require(java.util.UUID.fromString(attachmentId).toString() == attachmentId)
        return File(pictures,attachmentId)
    }

    fun detach(): Connection? {
        val old = network
        network = null
        return old
    }
    fun resume() {
        if (network == null) network = session?.connection()
    }
    fun close() = room.close()
}
