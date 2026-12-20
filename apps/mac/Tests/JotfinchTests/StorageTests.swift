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

extension StorageTests {
    func testFolderPersistenceValidationAndLocalIsolation() throws {
        let store = try Store(at:folder)
        XCTAssertEqual(try store.createFolder("  工作  "),"工作")
        try store.createFolder("Plans")
        for invalid in ["","  ","工作","plans","默认","已置顶","最近删除","全部备忘","有\n换行",String(repeating:"字",count:61)] {
            XCTAssertThrowsError(try store.createFolder(invalid))
        }
        XCTAssertThrowsError(try store.renameFolder("",to:"别名"))
        XCTAssertEqual(try store.renameFolder("工作",to:"草稿").changed,[])
        XCTAssertThrowsError(try store.renameFolder("草稿",to:"Plans"))
        let reopened = try Store(at:folder)
        XCTAssertEqual(Set(try reopened.folders()),["草稿","Plans"])
        XCTAssertEqual(try reopened.summaries().count,0)
        XCTAssertFalse(try reopened.hasPending())
        let other = try Store(at:folder.appendingPathComponent("other"))
        XCTAssertEqual(try other.folders(),[])
        XCTAssertEqual(Folder.named("").name,"默认")
        XCTAssertEqual(Folder.colorCode(for:""),0xE8B807)
        XCTAssertEqual(Folder.colorCode(for:"工作"),0xA954D7)
        XCTAssertEqual(Folder.colorCode(for:"旅行"),0xED6347)
    }

    func testRenamePreservesInflightOperationAndDeletedHistory() throws {
        let store = try Store(at:folder)
        let old = Note(rev:1,folder:"旅行",pinned:true,blocks:[Block(runs:[Run(text:"湖边")])])
        let history = Note(rev:1,folder:"旅行",pinned:true,deleted:true,blocks:[Block(runs:[Run(text:"海边")])])
        try store.consume(Page(cursor:1,notes:[old,history],more:false))
        var edited = old
        edited.blocks[0].runs.append(Run(text:"骑行",bold:true,size:.l))
        try store.save(edited)
        let inflight = try XCTUnwrap(store.next())
        let rename = try store.renameFolder("旅行",to:"远行")
        XCTAssertEqual(rename.changed,[old.id])
        XCTAssertEqual(try store.record(history.id)?.note,history)
        XCTAssertEqual(try store.next(),inflight)
        XCTAssertEqual(try store.folders(),["远行"])
        XCTAssertEqual(try store.folderCounts(),[.all:1,.pinned:1,.named("远行"):1,.trash:1])
        var acknowledged = edited
        acknowledged.rev = 2
        try store.acknowledge(inflight,server:acknowledged,conflict:false)
        let next = try XCTUnwrap(store.next())
        XCTAssertEqual(next.base,acknowledged)
        XCTAssertEqual(next.note.folder,"远行")
        XCTAssertEqual(next.note.blocks,edited.blocks)
        XCTAssertEqual(try store.summaries(.pinned).map(\.id),[old.id])
        XCTAssertEqual(try store.summaries(.trash).map(\.id),[history.id])
    }

    func testTaskProjectionUsesOnlyCurrentParagraphs() throws {
        let store = try Store(at:folder)
        let done = Block(type:.check,checked:true,runs:[Run(text:"已完成")])
        let task = Block(type:.check,runs:[Run(text:"去骑车",bold:true)])
        let blank = Block(type:.check,runs:[Run(text:"  "),Run(text:"　\t",bold:true)])
        let note = Note(folder:"运动",blocks:[Block(type:.title,runs:[Run(text:"周末")]),done,task,blank,Block(type:.check)])
        try store.save(note)
        _ = try store.next()
        let item = try XCTUnwrap(store.listings(.all,search:"骑车",tasks:true).first)
        XCTAssertEqual(item.task,task)
        XCTAssertEqual(item.note.id,note.id)
        XCTAssertEqual(try store.listings(.all,tasks:true).compactMap(\.task),[task,done])
        XCTAssertEqual(try store.listings(.named("运动"),search:"周末",tasks:true).count,2)
        XCTAssertEqual(try store.listings(.pinned,tasks:true).count,0)
        XCTAssertEqual(try store.record(note.id)?.note.blocks.suffix(2).first,blank)
        let widget = try store.widgetEntries(tasks:true,limit:1)
        XCTAssertEqual(widget.count,1)
        XCTAssertEqual(widget.entries.compactMap(\.task),[task])
        XCTAssertEqual(try store.widgetEntries(tasks:true,limit:5).entries.compactMap(\.task),[task,done])
        for index in 0..<10 { try store.save(Note(blocks:[Block(runs:[Run(text:String(index))])])) }
        let notes = try store.widgetEntries(tasks:false,limit:3)
        XCTAssertEqual(notes.count,11)
        XCTAssertEqual(notes.entries.count,3)
        var removed = note
        removed.deleted = true
        try store.save(removed)
        XCTAssertEqual(try store.listings(.all,tasks:true).count,0)
        XCTAssertEqual(try store.listings(.trash,tasks:true).count,2)
    }
}
