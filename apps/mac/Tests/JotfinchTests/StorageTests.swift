import XCTest
@testable import Jotfinch

final class StorageTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("jf-" + newID())
    }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func testOfflineRestartAndLostReceipt() throws {
        let n = Note(blocks: [Block(type: .check, runs: [Run(text: "🥚鸡蛋", bold: true, size: .l)])])
        var op: PushOperation!
        do {
            let store = try Store(at: folder)
            try store.save(n)
            op = try XCTUnwrap(store.next())
        }
        let reopened = try Store(at: folder)
        XCTAssertEqual(try reopened.next(), op)
        XCTAssertEqual(try reopened.summaries(search: "鸡").map(\.id), [n.id])
        var newer = n
        newer.blocks[0].checked = true
        try reopened.save(newer)
        var server = n
        server.rev = 1
        try reopened.acknowledge(op, server: server, conflict: false)
        let followup = try XCTUnwrap(reopened.next())
        XCTAssertNotEqual(followup.opId, op.opId)
        XCTAssertEqual(followup.base, server)
        XCTAssertTrue(followup.note.blocks[0].checked)
        XCTAssertEqual(try reopened.cursor(), 0)
        XCTAssertTrue(try reopened.acknowledge(op,server: server,conflict: false).isEmpty)
    }

    func testDeleteWhileDirtyAndConflictRecovery() throws {
        let store = try Store(at: folder)
        var n = Note(rev: 3, blocks: [Block(runs: [Run(text: "一")])])
        try store.consume(Page(cursor: 12, notes: [n], more: false))
        var remote = n
        remote.deleted = true
        remote.rev = 4
        n.blocks[0].runs = [Run(text: "二")]
        try store.save(n)
        try store.consume(Page(cursor: 13, notes: [remote], more: false))
        XCTAssertEqual(try store.record(n.id)?.note, n)
        let op = try XCTUnwrap(store.next())
        try store.acknowledge(op, server: remote, conflict: true)
        XCTAssertTrue(try store.record(n.id)!.note.deleted)
        XCTAssertEqual(try store.summaries(.trash).count, 1)
        XCTAssertEqual(try store.summaries().first?.title, "恢复副本 · 二")
        XCTAssertEqual(try store.next()?.note.rev, 0)
        XCTAssertEqual(try store.cursor(), 13)
    }

    func testRejectedPayloadDoesNotBlockOtherNotes() throws {
        let store = try Store(at: folder)
        var local = Note(blocks:[Block(runs:[Run(text:"暂时过大")])])
        try store.save(local)
        let op = try XCTUnwrap(store.next())
        try store.reject(op)
        XCTAssertTrue(try store.hasRejected())
        XCTAssertNil(try store.next())
        XCTAssertEqual(try store.record(local.id)?.note, local)
        let other = Note(blocks:[Block(runs:[Run(text:"仍可同步")])])
        try store.save(other)
        XCTAssertEqual(try store.next()?.note.id, other.id)
        local.blocks[0].runs = [Run(text:"精简")]
        try store.save(local)
        XCTAssertFalse(try store.hasRejected())
    }

    func testRoundTripAndLocalOnly() throws {
        let store = try Store(at: folder)
        try store.save(Note())
        XCTAssertNil(try store.next())
        var b = Block(type: .bullet)
        b.append(Run(text: "你"))
        b.append(Run(text: "好"))
        b.append(Run(text: "世界", bold: true))
        XCTAssertEqual(b.runs.count, 2)
        let n = Note(folder: "日记", pinned: true, blocks: [b])
        try store.save(n)
        XCTAssertEqual(try store.summaries(.named("日记")).first?.title, "你好世界")
        XCTAssertEqual(try store.record(n.id)?.note, n)
        XCTAssertThrowsError(try store.imageURL("../test"))
        XCTAssertThrowsError(try Service.validate("http://example.invalid"))
        XCTAssertThrowsError(try Service.validate("https://user@example.invalid"))
    }
}
