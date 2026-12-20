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
