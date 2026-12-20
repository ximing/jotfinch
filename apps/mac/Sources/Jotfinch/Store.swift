import Foundation
import SQLite3

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// The UI and sync coordinator serialize access on the main actor.
/// No transaction spans a suspension point or a network operation.
final class Store {
    private let db: OpaquePointer
    let folder: URL
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    init(at root: URL) throws {
        folder = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        let code = sqlite3_open(root.appendingPathComponent("notes.sqlite3").path, &handle)
        guard code == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure.storage("无法打开数据库")
        }
        db = handle
        sqlite3_busy_timeout(handle, 1000)
        encoder.outputFormatting = [.sortedKeys]
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA synchronous = FULL")
        try run("""
            CREATE TABLE IF NOT EXISTS notes (
                id TEXT PRIMARY KEY, state TEXT NOT NULL, title TEXT NOT NULL, detail TEXT NOT NULL,
                modified INTEGER NOT NULL, pinned INTEGER NOT NULL, deleted INTEGER NOT NULL,
                folder TEXT NOT NULL, body TEXT NOT NULL, dirty INTEGER NOT NULL
            )
            """)
        try run("CREATE INDEX IF NOT EXISTS modified ON notes (deleted, pinned DESC, modified DESC)")
        try run("CREATE INDEX IF NOT EXISTS pending ON notes (dirty, modified)")
        try run("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS local_folders (name TEXT PRIMARY KEY)")
        try run("CREATE TABLE IF NOT EXISTS images (id TEXT PRIMARY KEY, mime TEXT NOT NULL, pending INTEGER NOT NULL)")
    }

    deinit { sqlite3_close(db) }

    private var error: Failure { Failure.storage(String(cString: sqlite3_errmsg(db))) }

    @discardableResult
    private func run(_ sql: String, _ params: [String] = []) throws -> [[String]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw error }
        defer { sqlite3_finalize(stmt) }
        for (index, param) in params.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(index+1), param, Int32(param.utf8.count), transient) == SQLITE_OK
            else { throw error }
        }
        var result = [[String]]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(stmt)).map {
                    guard let ptr = sqlite3_column_text(stmt, $0) else { return "" }
                    return String(decoding: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, $0))), as: UTF8.self)
                })
            case SQLITE_DONE: return result
            default: throw error
            }
        }
    }

    private func transaction<T>(_ block: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try block()
            try run("COMMIT")
            return result
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    func metadata(_ key: String) throws -> String? {
        try run("SELECT value FROM meta WHERE key=?", [key]).first?.first
    }

    func setMetadata(_ value: String, for key: String) throws {
        try run("INSERT OR REPLACE INTO meta VALUES (?,?)", [key,value])
    }

    func cursor() throws -> Int64 { Int64(try metadata("cursor") ?? "") ?? 0 }

    func folders() throws -> [String] {
        try run("""
            SELECT name FROM local_folders
            UNION SELECT folder FROM notes WHERE deleted=0 AND folder<>''
            ORDER BY name COLLATE NOCASE
            """).map { $0[0] }
    }

    func folderCounts() throws -> [Folder:Int] {
        var counts: [Folder:Int] = [:]
        let rows = try run("SELECT deleted,folder,COUNT(*),SUM(pinned) FROM notes GROUP BY deleted,folder")
        for row in rows {
            let total = Int(row[2]) ?? 0
            if row[0] == "1" {
                counts[.trash,default:0] += total
            } else {
                counts[.all,default:0] += total
                counts[.pinned,default:0] += Int(row[3]) ?? 0
                counts[.named(row[1]),default:0] += total
            }
        }
        return counts
    }

    /// Empty folders belong to this local library. Other devices learn names
    /// from the existing folder field when their first note reaches the server.
    @discardableResult
    func createFolder(_ input: String) throws -> String {
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        let reserved = [Folder.all.name,Folder.pinned.name,Folder.trash.name,Folder.named("").name,"全部备忘录","未分类"]
        guard !name.isEmpty, name.utf16.count <= 60, !reserved.contains(name),
              name.rangeOfCharacter(from:.controlCharacters) == nil else { throw FolderError.invalid }
        guard try !folders().contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
        else { throw FolderError.duplicate }
        try run("INSERT INTO local_folders (name) VALUES (?)", [name])
        return name
    }

    func renameFolder(_ original: String, to input: String) throws -> (name:String, changed:Set<String>) {
        try transaction {
            guard !original.isEmpty, try folders().contains(original) else { throw FolderError.missing }
            let name = try createFolder(input)
            var changed = Set<String>()
            for row in try run("SELECT state FROM notes WHERE deleted=0 AND folder=?", [original]) {
                var record = try decoder.decode(Record.self,from:Data(row[0].utf8))
                record.note.folder = name
                record.note.updatedAt = nowMillis()
                record.rejected = nil
                try write(record)
                changed.insert(record.note.id)
            }
            try run("DELETE FROM local_folders WHERE name=?", [original])
            return (name,changed)
        }
    }

    func summaries(_ folder: Folder = .all, search: String = "") throws -> [Summary] {
        try listings(folder,search:search,tasks:false).map(\.note)
    }

    func listings(_ folder: Folder, search: String = "", tasks: Bool) throws -> [Listing] {
        try queryListings(folder,search:search,tasks:tasks).entries
    }

    /// The desktop card only needs 3 or 5 rows. Count active items in SQLite
    /// so no unseen titles/paragraphs are copied or decoded in the UI process.
    func widgetEntries(tasks: Bool, limit: Int) throws -> (count:Int,entries:[Listing]) {
        try queryListings(.all,search:"",tasks:tasks,limit:max(1,limit))
    }

    private func queryListings(_ folder: Folder, search: String, tasks: Bool, limit: Int? = nil)
        throws -> (count:Int,entries:[Listing]) {
        var sql = "SELECT n.id,n.title,n.detail,n.modified,n.pinned,n.folder"
        // Project only actual working paragraphs, never the sync shadow or
        // frozen outbox. Normal list browsing never parses the JSON document.
        if tasks {
            sql += ",block.value"
            if limit != nil {
                sql += ",SUM(CASE WHEN json_extract(block.value,'$.checked') THEN 0 ELSE 1 END) OVER ()"
            }
        }
        sql += " FROM notes n"
        if tasks { sql += ", json_each(n.state,'$.note.blocks') block" }
        sql += " WHERE n.deleted=?"
        var values = [folder == .trash ? "1" : "0"]
        if tasks {
            // Empty continuation lines stay editable in the original note.
            // SQLite trim defaults to ASCII space; include Unicode whitespace.
            sql += """
                 AND json_extract(block.value,'$.type')='check'
                 AND EXISTS (SELECT 1 FROM json_each(block.value,'$.runs') run
                             WHERE trim(json_extract(run.value,'$.text'),?) <> '')
                """
            values.append(" \t\r\n\u{0b}\u{0c}\u{85}\u{a0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}")
        }
        if folder == .pinned { sql += " AND n.pinned=1" }
        if case let .named(name) = folder { sql += " AND n.folder=?"; values.append(name) }
        if !search.isEmpty && !tasks { sql += " AND instr(lower(n.body),lower(?))>0"; values.append(search) }
        sql += " ORDER BY "
        if tasks { sql += "json_extract(block.value,'$.checked')," }
        sql += "n.pinned DESC,n.modified DESC,n.id"
        if tasks { sql += ",block.key" }
        if let limit { sql += " LIMIT " + String(limit) }
        let rows = try run(sql,values)
        let entries: [Listing] = try rows.compactMap { row in
            let summary = Summary(id:row[0], title:row[1], detail:row[2], modified:Int64(row[3]) ?? 0,
                                  pinned:row[4] == "1", folder:row[5])
            let task = tasks ? try decoder.decode(Block.self,from:Data(row[6].utf8)) : nil
            if let task, !search.isEmpty, !task.text.localizedCaseInsensitiveContains(search),
               !summary.title.localizedCaseInsensitiveContains(search) { return nil }
            return Listing(note:summary,task:task)
        }
        guard limit != nil else { return (entries.count,entries) }
        if tasks { return (Int(rows.first?.last ?? "") ?? 0,entries) }
        let count = try run("SELECT COUNT(*) FROM notes WHERE deleted=0").first?.first
        return (Int(count ?? "") ?? 0,entries)
    }

    func record(_ id: String) throws -> Record? {
        guard let json = try run("SELECT state FROM notes WHERE id=?", [id]).first?.first else { return nil }
        return try decoder.decode(Record.self, from: Data(json.utf8))
    }

    private func write(_ record: Record) throws {
        let n = record.note
        let data = try encoder.encode(record)
        try run("INSERT OR REPLACE INTO notes VALUES (?,?,?,?,?,?,?,?,?,?)", [
            n.id, String(decoding: data, as: UTF8.self), n.title, n.summary, String(n.updatedAt),
            n.pinned ? "1":"0", n.deleted ? "1":"0", n.folder, n.lines.joined(separator: "\n"),
            record.rejected == true ? "2" : (record.dirty ? "1" : "0")
        ])
    }

    /// The working revision, its shadow and outbox are one atomic SQLite row.
    func save(_ note: Note) throws {
        let old = try record(note.id)
        if !note.hasContent && old == nil { return }
        try write(Record(note: note, base: old?.base, frozen: old?.frozen))
    }

    // 400/413 are definitive rejections. Keep the content visible and editable,
    // but do not replay the same invalid payload ahead of every other note.
    func reject(_ op: PushOperation) throws {
        guard var row = try record(op.note.id), row.frozen == op else { return }
        row.frozen = nil
        row.rejected = row.note == op.note ? true : nil
        try write(row)
    }

    func hasRejected() throws -> Bool {
        try !run("SELECT 1 FROM notes WHERE dirty=2 LIMIT 1").isEmpty
    }

    func hasPending() throws -> Bool {
        try !run("SELECT 1 FROM notes WHERE dirty=1 LIMIT 1").isEmpty
    }

    func next() throws -> PushOperation? {
        guard let id = try run("SELECT id FROM notes WHERE dirty=1 ORDER BY modified, id LIMIT 1").first?.first,
              var row = try record(id) else { return nil }
        if let frozen = row.frozen { return frozen }
        let op = PushOperation(note: row.note, base: row.base)
        row.frozen = op
        try write(row)
        return op
    }

    @discardableResult
    func consume(_ page: Page) throws -> Set<String> {
        try transaction {
            guard page.cursor >= (try cursor()) else { return [] }
            var changed = Set<String>()
            for remote in page.notes {
                let local = try record(remote.id)
                if local?.dirty == true || (local?.note.rev ?? -1) >= remote.rev { continue }
                try write(Record(note: remote, base: remote))
                changed.insert(remote.id)
            }
            try setMetadata(String(page.cursor), for: "cursor")
            return changed
        }
    }

    @discardableResult
    func acknowledge(_ op: PushOperation, server: Note, conflict: Bool) throws -> Set<String> {
        try transaction {
            guard op.note.id == server.id, server.rev > 0 else { throw Failure.invalidResponse }
            guard let local = try record(server.id), local.frozen == op else { return [] }
            let latest = local.note
            var next = server
            var copy = conflict
            // A response may carry remote edits merged by the server. Never drop
            // them when rebasing keystrokes that landed after this request left.
            if !conflict && latest != op.note {
                next = latest
                next.rev = server.rev
                let sent = op.note
                if sent.blocks != server.blocks {
                    if latest.blocks == sent.blocks { next.blocks = server.blocks }
                    else if latest.blocks != server.blocks { copy = true }
                }
                if latest.pinned == sent.pinned { next.pinned = server.pinned }
                if latest.deleted == sent.deleted { next.deleted = server.deleted }
                if latest.folder == sent.folder { next.folder = server.folder }
                else if sent.folder != server.folder && latest.folder != server.folder { copy = true }
            }
            if copy {
                let recovery = latest.conflictCopy(deletedAtRemote: server.deleted)
                try write(Record(note: recovery))
                try write(Record(note: server, base: server))
                return [server.id, recovery.id]
            }
            try write(Record(note: next, base: server))
            return [server.id]
        }
    }

    func imageURL(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw Failure.invalidResponse }
        return folder.appendingPathComponent(id + ".image")
    }

    func putImage(_ data: Data, id: String, mime: String, local: Bool) throws {
        guard data.count <= 10 * 1024 * 1024 else { throw Failure.tooLarge }
        try data.write(to: imageURL(id), options: .atomic)
        try run("INSERT OR REPLACE INTO images VALUES (?,?,?)", [id,mime,local ? "1":"0"])
    }

    func pendingImages() throws -> [(String, String)] {
        try run("SELECT id,mime FROM images WHERE pending=1").map { ($0[0],$0[1]) }
    }

    func uploaded(_ id: String) throws { try run("UPDATE images SET pending=0 WHERE id=?", [id]) }
}
