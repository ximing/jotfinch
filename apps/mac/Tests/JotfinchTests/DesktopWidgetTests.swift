import AppKit
import XCTest
@testable import Jotfinch

final class DesktopWidgetTests: XCTestCase {
    func testWidgetIsOptInAndRestoresWithinItsOwnStore() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("jf-widget-" + newID())
            defer { try? FileManager.default.removeItem(at: root) }
            let first = try Store(at: root.appendingPathComponent("a"))
            let second = try Store(at: root.appendingPathComponent("b"))
            let task = Block(type: .check, runs: [Run(text: "充好车灯")])
            try first.save(Note(blocks: [Block(type: .title, runs: [Run(text: "出行")]), task]))

            let owner = App(store: first)
            let widget = owner.desktopWidget
            widget.restore()
            XCTAssertFalse(widget.isVisible)
            widget.toggle()
            XCTAssertTrue(widget.isVisible)
            let original = try XCTUnwrap(widget.panel)
            let medium = original.frame.size
            widget.setCompact(true)
            widget.setTasks(true)
            let small = original.frame.size
            XCTAssertLessThan(small.width, medium.width)
            XCTAssertLessThan(small.height, medium.height)
            XCTAssertEqual(original.contentView?.subviews.compactMap { $0 as? TickButton }.count, 1)
            widget.refresh()
            widget.detach()
            XCTAssertNil(original.contentView)
            XCTAssertNil(widget.panel)
            XCTAssertFalse(widget.isVisible)

            let other = App(store: second)
            other.desktopWidget.restore()
            XCTAssertFalse(other.desktopWidget.isVisible)
            XCTAssertNil(try second.metadata("widget.tab"))
            XCTAssertNil(try second.metadata("widget.visible"))
            let restored = App(store: try Store(at: first.folder))
            restored.desktopWidget.restore()
            XCTAssertEqual(restored.desktopWidget.panel?.frame.size, small)
            XCTAssertEqual(restored.desktopWidget.panel?.contentView?.subviews.compactMap { $0 as? TickButton }.count, 1)
            restored.desktopWidget.hide()
            widget.restore()
            XCTAssertFalse(widget.isVisible)
        }
    }
}
