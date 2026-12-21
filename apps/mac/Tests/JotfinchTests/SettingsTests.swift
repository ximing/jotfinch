import AppKit
import XCTest
@testable import Jotfinch

final class SettingsTests: XCTestCase {
    @MainActor
    private static func withLibrary(_ test: @MainActor (App, Library) throws -> Void) throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jf-settings-" + newID())
        defer { try? FileManager.default.removeItem(at: root) }
        let app = App(store: try Store(at: root))
        defer {
            app.settingsWindow?.close()
            app.desktopWidget.detach()
        }
        try test(app, Library(host: app))
    }

    func testOptionsOnlyOfferLocalActions() async throws {
        try await Self.withLibrary { app, library in
            for title in ["车票", "地图"] {
                try app.store.save(Note(folder: "旅行", blocks: [Block(type: .title, runs: [Run(text: title)])]))
            }
            library.reload(selectFirst: true)
            let creation = ["新建备忘录", "新建待办", "新建文件夹…"]
            XCTAssertEqual(library.items.numberOfSelectedRows, 1)
            XCTAssertEqual(library.optionsMenu().items.map(\.title), creation)

            library.select(.named("旅行"))
            let folderActions = creation + ["重命名文件夹…"]
            XCTAssertEqual(library.optionsMenu().items.map(\.title), folderActions)

            library.items.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
            let batch = library.optionsMenu().items
            XCTAssertEqual(batch.map { $0.isSeparatorItem ? "-" : $0.title },
                           ["移动 2 条备忘到", "导出所选备忘…", "-"] + folderActions)
            XCTAssertNotNil(batch.first?.submenu)
        }
    }

    func testFolderHeadingKeepsCreationSeparateFromEditing() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            for canEdit in [false, true] {
                var created = false
                var toggled = false
                let row = FolderHeading(editing: false, canEdit: canEdit, add: { created = true }) { toggled = true }
                row.frame = NSRect(x: 0, y: 0, width: 176, height: 44)
                row.layoutSubtreeIfNeeded()
                let buttons = row.subviews.compactMap { $0 as? Pill }.filter { !$0.isHidden }
                let add = try XCTUnwrap(buttons.first { $0.toolTip == "新建文件夹" })
                XCTAssertTrue(add.isEnabled)
                XCTAssertTrue(row.bounds.contains(add.frame))
                add.performClick(nil)
                XCTAssertTrue(created)
                XCTAssertFalse(toggled)
                XCTAssertEqual(buttons.count, canEdit ? 2 : 1)
                if canEdit {
                    let edit = try XCTUnwrap(buttons.first { $0 !== add })
                    XCTAssertLessThanOrEqual(edit.frame.maxX, add.frame.minX)
                    edit.performClick(nil)
                    XCTAssertTrue(toggled)
                }
            }
        }
    }

    @MainActor
    private static func control<T: NSControl>(_ type: T.Type, named name: String, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let control = view as? T, control.accessibilityLabel() == name { return control }
        for child in view.subviews {
            if let found = control(type, named: name, in: child) { return found }
        }
        return nil
    }

    func testDrawerAndCommandReuseSettingsAndObserveWidget() async throws {
        try await Self.withLibrary { app, library in
            library.frame = NSRect(x: 0, y: 0, width: 340, height: 466)
            library.reload()
            library.setDrawer(true)
            library.layoutSubtreeIfNeeded()
            let settings = try XCTUnwrap(Self.control(Pill.self, named: "设置", in: library))
            settings.performClick(nil)
            XCTAssertFalse(library.drawer)
            let window = try XCTUnwrap(app.settingsWindow)
            app.showSettings()
            XCTAssertTrue(window === app.settingsWindow)

            let widget = try XCTUnwrap(Self.control(NSSwitch.self, named: "显示桌面小组件", in: window.contentView))
            XCTAssertEqual(widget.state, .off)
            app.desktopWidget.toggle()
            XCTAssertEqual(widget.state, .on)
            app.desktopWidget.toggle()
            XCTAssertEqual(widget.state, .off)
            window.cancelOperation(nil)
            XCTAssertNil(app.settingsWindow)
        }
    }

    func testIsolatedStartupAndShortcutChanges() async throws {
        try await Self.withLibrary { app, _ in
            // Without a main window App uses in-memory preferences and never registers a system hot key.
            app.showSettings()
            let view = try XCTUnwrap(app.settingsWindow?.contentView)
            let startup = try XCTUnwrap(Self.control(NSSwitch.self, named: "登录 Mac 时启动 Jotfinch", in: view))
            startup.state = .on
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(startup.action), to: startup.target, from: startup))
            XCTAssertTrue(app.startsAtLogin)

            let shortcut = try XCTUnwrap(Self.control(NSSwitch.self, named: "启用全局速记快捷键", in: view))
            let letter = try XCTUnwrap(Self.control(NSPopUpButton.self, named: "速记快捷键字母或数字", in: view))
            letter.selectItem(withTitle: "K")
            shortcut.state = .on
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(shortcut.action), to: shortcut.target, from: shortcut))
            let saved = QuickShortcut(enabled: true, key: "K")
            XCTAssertEqual(app.quickShortcut, saved)
            XCTAssertThrowsError(try app.setQuickShortcut(QuickShortcut(enabled: true, key: "?")))
            XCTAssertEqual(app.quickShortcut, saved)
        }
    }
}
