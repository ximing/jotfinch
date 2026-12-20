import AppKit
import XCTest
@testable import Jotfinch

final class NoteDataTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("jf-versions-" + newID())
    }
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func testHistoryCoalescesTypingButKeepsDeletedParagraphsAndPendingOperations() throws {
        let db = try Store(at: root)
        var n = Note(blocks:[Block(type:.title, runs:[Run(text:"周末")])])
        try db.save(n)
        for _ in 1...30 {
            n.blocks[0].runs[0].text.append("游")
            try db.save(n)
        }
        XCTAssertEqual(try db.history(n.id).count,1)
        let full = n
        let frozen = try XCTUnwrap(db.next())
        n.blocks[0].runs[0].text = "新"
        try db.save(n)
        let entry = try XCTUnwrap(db.history(n.id).first)
        XCTAssertEqual(entry.note, full)
        let restored = try db.restoreHistory(noteID:n.id,snapshotID:entry.id)
        XCTAssertEqual(restored.blocks, full.blocks)
        XCTAssertEqual(try db.history(n.id).first?.note.blocks,n.blocks)
        XCTAssertEqual(try db.next(), frozen)
        db.leaveNote(n.id)
        n = restored
        n.blocks[0].runs[0].text.append("！")
        try db.save(n)
        XCTAssertEqual(try db.history(n.id).first?.note.blocks,restored.blocks)
        n.blocks.append(Block(type:.image,attachmentId:newID()))
        try db.save(n)
        n.blocks.removeLast()
        try db.save(n)
        XCTAssertEqual(try db.history(n.id).first?.note.imageIDs.count,1)
        for _ in 0..<25 { n.pinned.toggle(); try db.save(n) }
        XCTAssertEqual(try Store(at:root).history(n.id).count,20)
    }

    func testTrashRestoreAndRemoteRevisionRemainValid() throws {
        let db = try Store(at:root)
        var n = Note(rev:5,blocks:[Block(runs:[Run(text:"出门前")])])
        try db.consume(Page(cursor:1,notes:[n],more:false))
        n.rev = 6
        n.deleted = true
        try db.consume(Page(cursor:2,notes:[n],more:false))
        let entry = try XCTUnwrap(db.history(n.id).first)
        let restored = try db.restoreHistory(noteID:n.id, snapshotID:entry.id)
        XCTAssertFalse(restored.deleted)
        XCTAssertEqual(restored.rev,6)
        XCTAssertEqual(try db.next()?.base,n)
        let different = try Store(at:root.appendingPathComponent("other"))
        XCTAssertTrue(try different.history(n.id).isEmpty)
        XCTAssertThrowsError(try different.restoreHistory(noteID:n.id,snapshotID:entry.id))
    }

    func testSearchIndexesOnlyLiveBlocksOfThisAccount() throws {
        let db = try Store(at:root)
        let attachment = newID()
        let image = Block(type:.image, attachmentId:attachment)
        var n = Note(blocks:[Block(type:.title,runs:[Run(text:"骑行")]),image])
        try db.save(n)
        try db.putImage(ImageImportTests.sample(.png), id:attachment, mime:"image/png",local:true)
        XCTAssertEqual(try db.nextUnindexedImage(),attachment)
        try db.indexImage(attachment,text:"下桥后右转 Bicycle")
        XCTAssertNil(try db.nextUnindexedImage())
        XCTAssertEqual(try db.summaries(search:"右转").first?.id,n.id)
        XCTAssertEqual(try db.matchingBlock(noteID:n.id,search:"bicycle"),image.id)
        XCTAssertEqual(try db.matchingBlock(noteID:n.id,search:"骑行"),n.blocks[0].id)
        XCTAssertEqual(try db.matchingSnippet(noteID:n.id,search:"右转"),"图片文字 · 下桥后右转 Bicycle")
        let paragraph = Block(runs:[Run(text:String(repeating:"出发",count:80)),Run(text:"草原",bold:true),
                                    Run(text:String(repeating:"迎风",count:90))])
        n.blocks.append(paragraph)
        try db.save(n)
        XCTAssertEqual(try db.matchingBlock(noteID:n.id,search:"草原"),paragraph.id)
        let snippet = try XCTUnwrap(db.matchingSnippet(noteID:n.id,search:"草原"))
        XCTAssertTrue(snippet.hasPrefix("…出发出发出发出发草原"))
        XCTAssertTrue(snippet.hasSuffix("…"))
        let other = try Store(at:root.appendingPathComponent("other"))
        try other.save(n)
        XCTAssertTrue(try other.summaries(search:"右转").isEmpty)
        n.blocks.remove(at:1)
        try db.save(n)
        XCTAssertTrue(try db.summaries(search:"右转").isEmpty)
    }

    func testMarkdownEscapingRelativeImagesAndAllOrNothingExport() throws {
        let db = try Store(at:root)
        let id = newID(), bytes = try ImageImportTests.sample(.png)
        try db.putImage(bytes,id:id,mime:"image/png",local:true)
        let first = Note(blocks:[
            Block(type:.title,runs:[Run(text:"../计划/出门")]),
            Block(type:.check,checked:true,runs:[Run(text:"头盔",bold:true)]),
            Block(type:.check,runs:[Run(text:"[链接](javascript:test)")]),
            Block(type:.text,runs:[Run(text:"  户外  ",bold:true,size:.l),Run(text:"手套",size:.s)]),
            Block(type:.image, attachmentId:id)
        ])
        let temp = try MarkdownExport.prepare([first], originals:root, parent:root)
        let directory = try MarkdownExport.publish(temp,title:first.title)
        XCTAssertEqual(directory.deletingLastPathComponent().standardizedFileURL.path,root.standardizedFileURL.path)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            .first { $0.pathExtension == "md" })
        let markdown = try String(contentsOf:file,encoding:.utf8)
        XCTAssertTrue(markdown.contains("- [x] **头盔**"))
        XCTAssertTrue(markdown.contains("<big>  **户外**  </big><small>手套</small>"))
        XCTAssertTrue(markdown.contains(#"- [ ] \[链接\]"#))
        XCTAssertTrue(markdown.contains("![图片](images/" + id + ".png)"))
        XCTAssertEqual(try Data(contentsOf:directory.appendingPathComponent("images/" + id + ".png")),bytes)
        let broken = Note(blocks:[Block(type:.image,attachmentId:"../../private")])
        let missing = Note(blocks:[Block(type:.image,attachmentId:newID())])
        for bad in [broken, missing] {
            XCTAssertThrowsError(try MarkdownExport.prepare([first,bad],originals:root,parent:root))
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath:root.path).contains {$0.hasPrefix(".jotfinch-export-")})
    }

    func testBatchMoveSkipsDeletedAndPreservesUnacknowledgedWrite() throws {
        let store = try Store(at:root)
        let n = Note(blocks:[Block(runs:[Run(text:"路线")])])
        let trash = Note(deleted:true,blocks:[Block(runs:[Run(text:"旧版")])])
        try store.save(n)
        let pending = try store.next()
        try store.save(trash)
        let name = try store.createFolder("旅行")
        let moved = try store.moveNotes([n.id,trash.id],to:name)
        XCTAssertEqual(moved,[n.id])
        XCTAssertEqual(try store.record(n.id)?.note.folder,name)
        XCTAssertEqual(try store.record(n.id)?.frozen,pending)
        XCTAssertEqual(try store.record(trash.id)?.note.folder,"")
    }
}
