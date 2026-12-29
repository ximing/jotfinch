import AppKit
import XCTest
@testable import Jotfinch

final class LibraryLayoutTests: XCTestCase {
    func testToolbarAcrossWindowSizesAndDeletedNotes() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("jf-layout-" + newID())
            defer { try? FileManager.default.removeItem(at: root) }
            let app = App(store: try Store(at: root))
            defer { app.desktopWidget.detach() }
            let library = Library(host: app)
            var note = Note(folder: "旅行", blocks: [Block(type: .check, runs: [Run(text: "雨衣")])])
            try app.store.save(note)
            library.frame = NSRect(x: 0, y: 0, width: 1000, height: 690)
            library.reveal(note)
            let editor = library.editor
            editor.body.setSelectedRange(NSRange(location: 1, length: 0))
            for width: CGFloat in [1000, 920, 919, 684, 680, 679, 340, 1170] {
                library.setFrameSize(NSSize(width: width, height: 690))
                library.layoutSubtreeIfNeeded()
                XCTAssertTrue(library.editorVisible)
                XCTAssertEqual(editor.hasSidebar, width >= 920)
                XCTAssertEqual(editor.body.selectedRange().location, 1)
                let tools = editor.subviews.compactMap { $0 as? Tool }.filter { !$0.isHidden }
                XCTAssertEqual(tools.count, width < 680 ? 13 : 12)
                for (i, tool) in tools.enumerated() {
                    XCTAssertTrue(editor.bounds.contains(tool.frame), "width \(width), \(tool.toolTip ?? "")")
                    XCTAssertNotNil(tool.image)
                    XCTAssertFalse(tools.dropFirst(i+1).contains { $0.frame.intersects(tool.frame) })
                }
            }
            // Exercise the actual buttons without routing edits to the app's sync queue.
            editor.body.onChange = nil
            let tools = editor.subviews.compactMap { $0 as? Tool }
            try XCTUnwrap(tools.first { $0.toolTip == "编号列表" }).performClick(nil)
            XCTAssertEqual(editor.body.blocks.first?.type, .ordered)
            try XCTUnwrap(tools.first { $0.toolTip == "撤销 (⌘Z)" }).performClick(nil)
            XCTAssertEqual(editor.body.blocks.first?.type, .check)
            try XCTUnwrap(tools.first { $0.toolTip == "重做 (⇧⌘Z)" }).performClick(nil)
            XCTAssertEqual(editor.body.blocks.first?.type, .ordered)
            note.deleted = true
            editor.present(note)
            XCTAssertFalse(editor.body.isEditable)
            let enabled = editor.subviews.compactMap { $0 as? Tool }.filter { $0.isEnabled && !$0.isHidden }
            XCTAssertEqual(Set(enabled.compactMap(\.toolTip)), ["历史版本与导出", "恢复"])
        }
    }

    func testListsAlignWithTextWithoutChangingStickyNoteMargins() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            for compact in [false, true] {
                let body = BodyView.create(compact: compact)
                body.load([Block(runs: [Run(text: "路线")]), Block(type: .check, runs: [Run(text: "带雨衣")])], reset: true)
                let text = try XCTUnwrap(body.textStorage)
                let first = try XCTUnwrap(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                let check = try XCTUnwrap(text.attribute(.paragraphStyle, at: 3, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertEqual(first.firstLineHeadIndent, 0)
                XCTAssertEqual(check.headIndent, check.firstLineHeadIndent)
                XCTAssertEqual(check.headIndent, compact ? 0 : 29)
                body.toggle(1)
                XCTAssertTrue(body.blocks[1].checked)
                body.undoEdit()
                XCTAssertFalse(body.blocks[1].checked)
                body.undoEdit(redo: true)
                XCTAssertTrue(body.blocks[1].checked)
            }
        }
    }
}
