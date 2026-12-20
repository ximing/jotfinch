import Foundation
import SQLite3

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// The UI and sync coordinator serialize access on the main actor.
/// No transaction spans a suspension point or a network operation.
struct HistorySnapshot {
    let id: Int64
    let createdAt: Int64
    let note: Note
}

final class Store {
    var imagesChanged: (() -> Void)?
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
        try run("CREATE TABLE IF NOT EXISTS image_text (id TEXT PRIMARY KEY, body TEXT NOT NULL)")
        try run("CREATE TABLE IF NOT EXISTS history (seq INTEGER PRIMARY KEY AUTOINCREMENT, note_id TEXT NOT NULL, created INTEGER NOT NULL, state TEXT NOT NULL)")
        try run("CREATE INDEX IF NOT EXISTS versions ON history (note_id, seq DESC)")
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
                let old = record.note
                record.note.folder = name
                record.note.updatedAt = nowMillis()
                record.rejected = nil
                try write(record, previous: old)
                changed.insert(record.note.id)
            }
            try run("DELETE FROM local_folders WHERE name=?", [original])
            return (name,changed)
        }
    }

    @discardableResult
    func moveNotes(_ ids: Set<String>, to name: String) throws -> Set<String> {
        try transaction {
            guard try name.isEmpty || folders().contains(name) else { throw FolderError.missing }
            var changed = Set<String>()
            let date = nowMillis()
            for id in ids {
                guard var row = try record(id), !row.note.deleted, row.note.folder != name else { continue }
                let previous = row.note
                row.note.folder = name
                row.note.updatedAt = date
                row.rejected = nil
                try write(row, previous: previous)
                changed.insert(id)
            }
            return changed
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
        if !search.isEmpty && !tasks {
            sql += """
                 AND (instr(lower(n.body),lower(?))>0 OR EXISTS (
                    SELECT 1 FROM json_each(n.state,'$.note.blocks') b
                    JOIN image_text o ON o.id=json_extract(b.value,'$.attachmentId')
                    WHERE json_extract(b.value,'$.type')='image' AND instr(lower(o.body),lower(?))>0
                 ))
                """
            values += [search, search]
        }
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

    /// Text recognition is local to this database. Only the currently visible
    /// note blocks participate in search, never outbox copies or old versions.
    func nextUnindexedImage() throws -> String? {
        try run("""
            SELECT i.id FROM images i LEFT JOIN image_text t ON i.id=t.id
            WHERE t.id IS NULL ORDER BY i.rowid DESC LIMIT 1
            """).first?.first
    }

    func indexImage(_ id: String, text: String) throws {
        try run("INSERT OR REPLACE INTO image_text SELECT id, ? FROM images WHERE id=?",
                [String(text.prefix(32_000)), id])
    }

    private func firstMatch(noteID: String, search: String) throws
        -> (block: String, text: String, range: Range<String.Index>, ocr: Bool)? {
        guard !search.isEmpty, let note = try record(noteID)?.note else { return nil }
        for block in note.blocks {
            let body = block.summary
            if let range = body.range(of: search, options: .caseInsensitive) {
                return (block.id, body, range, false)
            }
            if block.type == .image, let id = block.attachmentId,
               let text = try run("SELECT body FROM image_text WHERE id=?", [id]).first?.first,
               let range = text.range(of: search, options: .caseInsensitive) {
                return (block.id, text, range, true)
            }
        }
        return nil
    }

    func matchingBlock(noteID: String, search: String) throws -> String? {
        try firstMatch(noteID: noteID, search: search)?.block
    }

    func matchingSnippet(noteID: String, search: String) throws -> String? {
        guard let hit = try firstMatch(noteID: noteID, search: search) else { return nil }
        let text = hit.text
        let start = text.index(hit.range.lowerBound, offsetBy: hit.ocr ? -4 : -8,
                               limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(hit.range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
        var snippet = hit.ocr ? "图片文字 · " : ""
        if start != text.startIndex { snippet += "…" }
        snippet += text[start..<end].components(separatedBy: .newlines).joined(separator: " ")
        if end != text.endIndex { snippet += "…" }
        return snippet
    }

    func history(_ noteID: String) throws -> [HistorySnapshot] {
        try run("SELECT seq,created,state FROM history WHERE note_id=? ORDER BY seq DESC LIMIT 20", [noteID])
            .map { row in
                HistorySnapshot(id: Int64(row[0]) ?? 0, createdAt: Int64(row[1]) ?? 0,
                                note: try decoder.decode(Note.self, from: Data(row[2].utf8)))
            }
    }

    private func snapshot(_ note: Note, force: Bool, at time: Int64) throws {
        if !force,
           let prior = try run("SELECT created FROM history WHERE note_id=? ORDER BY seq DESC LIMIT 1",
                               [note.id]).first?.first.flatMap(Int64.init),
           time >= prior, time - prior < 60_000 { return }
        let data = try encoder.encode(note)
        try run("INSERT INTO history (note_id,created,state) VALUES (?,?,?)",
                [note.id, String(time), String(decoding: data, as: UTF8.self)])
        try run("""
            DELETE FROM history WHERE note_id=? AND seq NOT IN
            (SELECT seq FROM history WHERE note_id=? ORDER BY seq DESC LIMIT 20)
            """, [note.id, note.id])
    }

    /// Restore content onto the latest revision, retaining its shadow and any
    /// operation already in flight. Restoration itself remains reversible.
    @discardableResult
    func restoreHistory(noteID: String, snapshotID: Int64) throws -> Note {
        try transaction {
            guard var row = try record(noteID),
                  let json = try run("SELECT state FROM history WHERE note_id=? AND seq=?",
                                     [noteID, String(snapshotID)]).first?.first else { throw Failure.invalidResponse }
            var note = try decoder.decode(Note.self, from: Data(json.utf8))
            guard note.id == noteID else { throw Failure.invalidResponse }
            let time = nowMillis()
            try snapshot(row.note, force: true, at: time)
            note.rev = row.note.rev
            note.deleted = false
            note.updatedAt = time
            row.note = note
            row.rejected = nil
            try write(row)
            return note
        }
    }

    private var edited = Set<String>()

    func leaveNote(_ id: String) { edited.remove(id) }

    private func destructiveChange(from old: Note, to next: Note) -> Bool {
        guard old.blocks != next.blocks else { return false }
        let byID = Dictionary(next.blocks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for block in old.blocks {
            let after = byID[block.id]
            if block.attachmentId != after?.attachmentId { return true }
            if block.runs == after?.runs { continue }
            let text = block.text
            if text.isEmpty { continue }
            let replacement = after?.text ?? ""
            if replacement.isEmpty { return true }
            let a = text.utf16, b = replacement.utf16
            if replacement.hasPrefix(text) { continue }
            var removed = a.count
            for (x, y) in zip(a, b) {
                if x != y { break }
                removed -= 1
            }
            for (x, y) in zip(a.reversed(), b.reversed()) {
                if x != y || removed == 0 { break }
                removed -= 1
            }
            if removed >= 40 || (removed >= 3 && removed * 3 >= a.count) ||
                (removed == a.count && !replacement.contains(text)) { return true }
        }
        return false
    }

    private func write(_ record: Record, previous: Note? = nil) throws {
        if let previous {
            let next = record.note
            let structural = previous.deleted != next.deleted || previous.folder != next.folder ||
                previous.pinned != next.pinned
            if structural || previous.blocks != next.blocks {
                let force = structural || !edited.contains(previous.id) || destructiveChange(from: previous, to: next)
                try snapshot(previous, force: force, at: nowMillis())
                edited.insert(previous.id)
            }
        }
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
        try transaction {
            try write(Record(note: note, base: old?.base, frozen: old?.frozen), previous: old?.note)
        }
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
                try write(Record(note: remote, base: remote), previous: local?.note)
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
                try write(Record(note: server, base: server), previous: latest)
                return [server.id, recovery.id]
            }
            try write(Record(note: next, base: server), previous: latest)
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
        try transaction {
            try run("INSERT OR REPLACE INTO images VALUES (?,?,?)", [id,mime,local ? "1":"0"])
            try run("DELETE FROM image_text WHERE id=?", [id])
        }
        imagesChanged?()
    }

    /// Prepare each file privately, retaining only its metadata in memory.
    /// Publish the outbox in one transaction after every item has validated.
    func importImages(count: Int, prepare: (Int) throws -> (bytes: Data, mime: String)) throws -> [String] {
        guard count > 0 else { return [] }
        let files = FileManager.default
        let staging = folder.appendingPathComponent(".import-" + newID(), isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        var entries: [(id: String, mime: String)] = []
        for index in 0..<count {
            try autoreleasepool {
                let (data, mime) = try prepare(index)
                guard !data.isEmpty, data.count <= 10 * 1024 * 1024,
                      ["image/png", "image/jpeg", "image/webp"].contains(mime)
                else { throw Failure.invalidResponse }
                let id = newID()
                try data.write(to: staging.appendingPathComponent(id), options: .withoutOverwriting)
                entries.append((id, mime))
            }
        }
        var published: [URL] = []
        do {
            try transaction {
                for item in entries {
                    let url = try imageURL(item.id)
                    try files.moveItem(at: staging.appendingPathComponent(item.id), to: url)
                    published.append(url)
                    try run("INSERT INTO images (id, mime, pending) VALUES (?, ?, 1)", [item.id, item.mime])
                }
            }
        } catch {
            for file in published { try? files.removeItem(at: file) }
            throw error
        }
        imagesChanged?()
        return entries.map { $0.id }
    }

    func pendingImages() throws -> [(String, String)] {
        try run("SELECT id,mime FROM images WHERE pending=1").map { ($0[0],$0[1]) }
    }

    func uploaded(_ id: String) throws { try run("UPDATE images SET pending=0 WHERE id=?", [id]) }
}
