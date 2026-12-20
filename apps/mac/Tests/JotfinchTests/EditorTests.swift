import AppKit
import XCTest
@testable import Jotfinch

final class EditorTests: XCTestCase {
    func testChecklistRoundTripAndHistory() async {
        await MainActor.run {
            _ = NSApplication.shared
            let editor = BodyView.create(compact:true)
            let notes = [
                Block(type:.title,runs:[Run(text:"周末购物清单")]),
                Block(type:.check,runs:[Run(text:"鸡蛋")]),
                Block(type:.check,runs:[Run(text:"牛奶",bold:true,size:.l)])
            ]
            editor.load(notes,reset:true)
            editor.toggle(1)
            XCTAssertTrue(editor.blocks[1].checked)
            XCTAssertEqual(editor.blocks[2], notes[2])
            editor.undoEdit()
            XCTAssertEqual(editor.blocks,notes)
            editor.undoEdit(redo:true)
            XCTAssertTrue(editor.blocks[1].checked)
            XCTAssertFalse(editor.string.contains("☑"))
            editor.setSelectedRange((editor.string as NSString).range(of:"牛奶"))
            editor.mark(size:.s)
            XCTAssertTrue(editor.blocks[2].runs[0].bold)
            XCTAssertEqual(editor.blocks[2].runs[0].size,.s)
        }
    }

    func testSplittingKeepsParagraphIdentity() async {
        await MainActor.run {
            _ = NSApplication.shared
            let editor = BodyView.create(compact:false)
            let b = Block(type:.check,runs:[Run(text:"🥒咖啡")])
            editor.load([b],reset:true)
            editor.setSelectedRange(NSRange(location:2,length:0))
            editor.insertNewline(nil)
            XCTAssertEqual(editor.blocks.map(\.text),["🥒","咖啡"])
            XCTAssertEqual(editor.blocks.first?.id,b.id)
            XCTAssertNotEqual(editor.blocks.last?.id,b.id)
            XCTAssertEqual(editor.blocks.last?.type,.check)
        }
    }
}

extension EditorTests {
    func testSharedRichNoteRoundTripsThroughTextEditor() async throws {
        var root = URL(fileURLWithPath:#filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let original = try Data(contentsOf:root.appendingPathComponent("docs/fixtures/rich-note.json"))
        let note = try JSONDecoder().decode(Note.self,from:original)
        try await MainActor.run {
            _ = NSApplication.shared
            let editor = BodyView.create(compact:false)
            editor.load(note.blocks,reset:true)
            XCTAssertEqual(editor.blocks.map(\.type),[.title,.heading,.text,.bullet,.ordered,.check,.check,.image,.text])
            XCTAssertEqual(editor.blocks[2].runs.map(\.size),[.m,.l,.s])
            XCTAssertEqual(editor.blocks[2].runs.map(\.bold),[false,true,false])
            XCTAssertEqual(note.imageIDs,["5f34f680-a32b-48b3-9316-000000000011"])
            let attachment = (editor.string as NSString).range(of:"\u{fffc}")
            XCTAssertNotEqual(attachment.location,NSNotFound)
            if attachment.location != NSNotFound {
                XCTAssertNotNil(editor.textStorage?.attribute(.attachment,at:attachment.location,effectiveRange:nil))
            }
            editor.focusBlock(note.blocks[6].id)
            XCTAssertEqual(editor.selectedRange().location,(editor.string as NSString).range(of:"带上备用内胎").location)
            editor.toggle(6)
            XCTAssertTrue(editor.blocks[6].checked)
            XCTAssertEqual(editor.blocks.map(\.id),note.blocks.map(\.id))
            editor.undoEdit()
            var result = note
            result.blocks = editor.blocks
            let encoded = try JSONEncoder().encode(result)
            XCTAssertEqual(try JSONSerialization.jsonObject(with:encoded) as? NSDictionary,
                           try JSONSerialization.jsonObject(with:original) as? NSDictionary)
        }
    }
}
