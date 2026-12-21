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

    @MainActor
    private static func assertPillGeometry(_ pill: Pill, centered: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let cell = try XCTUnwrap(pill.cell as? PillCell, file: file, line: line)
        XCTAssertFalse(pill.title.hasPrefix(" "), "Pill title should not use leading-space hack", file: file, line: line)
        let imageRect = cell.imageRect(forBounds: pill.bounds)
        let titleRect = cell.titleRect(forBounds: pill.bounds)
        XCTAssertFalse(imageRect.isEmpty, file: file, line: line)
        XCTAssertFalse(titleRect.isEmpty, file: file, line: line)
        XCTAssertGreaterThanOrEqual(imageRect.minX, pill.horizontalPadding - 0.01, file: file, line: line)
        XCTAssertEqual(titleRect.minX - imageRect.maxX, pill.iconSpacing, accuracy: 0.01, file: file, line: line)
        let font = try XCTUnwrap(pill.font, file: file, line: line)
        let naturalWidth = ceil((pill.title as NSString).size(withAttributes: [.font: font]).width)
        XCTAssertGreaterThanOrEqual(titleRect.width, naturalWidth - 0.5, "Pill text should not clip", file: file, line: line)
        XCTAssertLessThanOrEqual(titleRect.maxX, pill.bounds.width - pill.horizontalPadding + 0.01, file: file, line: line)
        if centered {
            let leftMargin = imageRect.minX
            let rightMargin = pill.bounds.width - titleRect.maxX
            XCTAssertEqual(leftMargin, rightMargin, accuracy: 1.5, file: file, line: line)
        } else {
            XCTAssertEqual(imageRect.minX, pill.horizontalPadding, accuracy: 0.01, file: file, line: line)
        }
    }

    func testPillCellGeometryForAttachSettingsAndWidgetCTA() async throws {
        try await Self.withLibrary { app, library in
            let note = Note(blocks: [Block(type: .title, runs: [Run(text: "布局验证")])])
            try app.store.save(note)
            library.frame = NSRect(x: 0, y: 0, width: 1080, height: 680)
            library.reload(selectFirst: true)
            library.layoutSubtreeIfNeeded()

            // Left-aligned sidebar "设置" pill
            let settings = try XCTUnwrap(Self.control(Pill.self, named: "设置", in: library))
            XCTAssertEqual(settings.alignment, .left)
            XCTAssertEqual(settings.horizontalPadding, 12)
            XCTAssertEqual(settings.iconSpacing, 7)
            XCTAssertEqual(settings.frame.minX, 11)
            try Self.assertPillGeometry(settings, centered: false)

            // Centered editor "贴到桌面" / "从桌面移除" pill
            let attach = try XCTUnwrap(library.editor.subviews.compactMap { $0 as? Pill }.first { $0.title == "贴到桌面" })
            try Self.assertPillGeometry(attach, centered: true)

            app.desktop(note)
            defer {
                app.desktop(note)
                UserDefaults.standard.removeObject(forKey: "NSWindow Frame Jotfinch.Desktop." + note.id)
            }
            library.editor.updateToolbar()
            library.editor.layoutSubtreeIfNeeded()
            XCTAssertEqual(attach.title, "从桌面移除")
            try Self.assertPillGeometry(attach, centered: true)

            // Verify no collision between status label and attach pill
            let status = try XCTUnwrap(library.editor.subviews.compactMap { $0 as? NSTextField }.first { $0.frame.minY < 30 })
            XCTAssertLessThanOrEqual(status.frame.maxX, attach.frame.minX)

            // Centered empty-state DesktopWidget CTA pills (both notes & tasks)
            let emptyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("jf-empty-cta-" + newID())
            defer { try? FileManager.default.removeItem(at: emptyRoot) }
            let emptyApp = App(store: try Store(at: emptyRoot))
            defer { emptyApp.desktopWidget.detach() }
            emptyApp.desktopWidget.show()
            let noteCTA = try XCTUnwrap(emptyApp.desktopWidget.panel?.contentView?.subviews.compactMap { $0 as? Pill }.first { $0.title == "新建第一条备忘" })
            try Self.assertPillGeometry(noteCTA, centered: true)

            emptyApp.desktopWidget.setTasks(true)
            let taskCTA = try XCTUnwrap(emptyApp.desktopWidget.panel?.contentView?.subviews.compactMap { $0 as? Pill }.first { $0.title == "新建第一项待办" })
            try Self.assertPillGeometry(taskCTA, centered: true)
        }
    }

    func testThemeSwitchingSettingsMenuAndDynamicInkResolution() async throws {
        try await Self.withLibrary { app, _ in
            let originalAppearance = NSApp.appearance
            let originalMenu = NSApp.mainMenu
            defer {
                NSApp.appearance = originalAppearance
                NSApp.mainMenu = originalMenu
            }

            app.buildMenu()
            let viewMenu = try XCTUnwrap(NSApp.mainMenu?.items.first { $0.submenu?.title == "显示" }?.submenu)
            let themeMenu = try XCTUnwrap(viewMenu.items.first { $0.title == "外观" }?.submenu)
            XCTAssertEqual(themeMenu.items.map(\.title), ["跟随系统", "浅色", "深色"])
            XCTAssertEqual(themeMenu.items.map(\.state), [.on, .off, .off])

            app.showSettings()
            let view = try XCTUnwrap(app.settingsWindow?.contentView)
            let manage = try XCTUnwrap(Self.control(NSButton.self, named: "管理桌面便签", in: view))
            XCTAssertEqual(manage.title, "管理")
            XCTAssertTrue(manage.imageHugsTitle)

            let segmented = try XCTUnwrap(Self.control(NSSegmentedControl.self, named: "主题外观", in: view))
            XCTAssertEqual(segmented.segmentCount, 3)
            XCTAssertEqual(segmented.selectedSegment, 0)

            // Switch to Dark via SettingsWindow segmented control
            segmented.selectedSegment = 2
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(segmented.action), to: segmented.target, from: segmented))
            XCTAssertEqual(app.themeMode, .dark)
            XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
            XCTAssertEqual(themeMenu.items.map(\.state), [.off, .off, .on])

            // Switch to Light via SettingsWindow segmented control
            segmented.selectedSegment = 1
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(segmented.action), to: segmented.target, from: segmented))
            XCTAssertEqual(app.themeMode, .light)
            XCTAssertEqual(NSApp.appearance?.name, .aqua)
            XCTAssertEqual(themeMenu.items.map(\.state), [.off, .on, .off])

            // Switch back to System via App.setThemeMode
            app.setThemeMode(.system)
            XCTAssertEqual(app.themeMode, .system)
            XCTAssertNil(NSApp.appearance)
            XCTAssertEqual(segmented.selectedSegment, 0)
            XCTAssertEqual(themeMenu.items.map(\.state), [.on, .off, .off])

            // Verify Ink light vs dark resolution
            func resolve(_ color: NSColor, mode: ThemeMode) throws -> NSColor {
                let appearance = try XCTUnwrap(mode.appearance)
                var resolved: NSColor?
                appearance.performAsCurrentDrawingAppearance {
                    resolved = color.usingColorSpace(.sRGB)
                }
                return try XCTUnwrap(resolved)
            }
            let lightPaper = try resolve(Ink.paper, mode: .light)
            let darkPaper = try resolve(Ink.paper, mode: .dark)
            XCTAssertGreaterThan(lightPaper.redComponent, 0.95)
            XCTAssertLessThan(darkPaper.redComponent, 0.2)

            let lightText = try resolve(Ink.text, mode: .light)
            let darkText = try resolve(Ink.text, mode: .dark)
            XCTAssertLessThan(lightText.redComponent, 0.2)
            XCTAssertGreaterThan(darkText.redComponent, 0.9)

            let lightHoney = try resolve(Ink.honey, mode: .light)
            let darkHoney = try resolve(Ink.honey, mode: .dark)
            XCTAssertNotEqual(lightHoney, darkHoney)
        }
    }
}
