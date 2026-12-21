import AppKit

/// The interactive panel runs in the main app, so it can use the active store
/// without duplicating notes in a shared container or a cached system timeline.
@MainActor
final class DesktopWidget: NSObject, NSWindowDelegate {
    private weak var host: App?
    private(set) var panel: NSPanel?
    private var scope: UUID?
    private var compact = false
    private var tasks = false
    private var timer: Timer?
    private var isolated: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["JF_DEMO_HOME"] != nil
        #else
        return false
        #endif
    }
    var isVisible: Bool { panel != nil }

    init(host: App) { self.host = host }

    private var current: App? {
        guard let host, scope == host.scope, panel != nil else { return nil }
        return host
    }

    private var size: NSSize {
        compact ? NSSize(width: 278, height: 224) : NSSize(width: 328, height: 328)
    }

    func restore() {
        guard (try? host?.store.metadata("widget.visible")) == "1" else { return }
        show()
    }

    func toggle() {
        if isVisible { hide() } else { show() }
    }

    func show() {
        if let panel, current != nil { panel.orderFrontRegardless(); return }
        guard let host else { return }
        if panel != nil { detach() }
        do {
            tasks = try host.store.metadata("widget.tab") == "tasks"
            compact = try host.store.metadata("widget.size") == "small"
            let storedPosition = isolated ? nil : try host.store.metadata("widget.frame")
            try host.store.setMetadata("1", for: "widget.visible")
            scope = host.scope
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.title = "Jotfinch 桌面小组件"
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.isFloatingPanel = false
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.isMovableByWindowBackground = true
            p.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            panel = p
            if let storedPosition, !NSRectFromString(storedPosition).isEmpty {
                p.setFrameOrigin(NSRectFromString(storedPosition).origin)
            } else if let screen = NSScreen.main?.visibleFrame {
                p.setFrameTopLeftPoint(NSPoint(x: screen.minX + 24, y: screen.maxY - 24))
            }
            restoreVisible()
            p.delegate = self
            render()
            p.orderFrontRegardless()
            host.widgetVisibilityChanged()
        } catch { host.fail(error) }
    }

    func restoreVisible() {
        guard let panel, let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let frame = panel.frame
        let origin = NSPoint(x: max(screen.minX, min(frame.minX, screen.maxX - frame.width)),
                             y: max(screen.minY, min(frame.minY, screen.maxY - frame.height)))
        if origin != frame.origin { panel.setFrameOrigin(origin) }
    }

    func windowDidMove(_ notification: Notification) {
        guard let p = notification.object as? NSPanel, p === panel else { return }
        rememberPosition()
    }

    private func rememberPosition() {
        guard !isolated, let panel, let host = current else { return }
        try? host.store.setMetadata(NSStringFromRect(panel.frame), for: "widget.frame")
    }

    func hide() {
        do { try current?.store.setMetadata("0", for: "widget.visible") }
        catch { host?.fail(error) }
        detach()
    }

    /// Called before changing accounts. Drop both the window and its contents
    /// synchronously. The old account's opt-in and location stay in its own DB.
    func detach() {
        timer?.invalidate()
        timer = nil
        guard let p = panel else { return }
        rememberPosition()
        scope = nil
        panel = nil
        p.delegate = nil
        p.orderOut(nil)
        p.contentView = nil
        p.close()
        host?.widgetVisibilityChanged()
    }

    func setTasks(_ on: Bool) {
        guard let host = current else { return }
        tasks = on
        do { try host.store.setMetadata(on ? "tasks" : "notes", for: "widget.tab") }
        catch { host.fail(error) }
        render()
    }

    func setCompact(_ on: Bool) {
        guard let host = current, let panel else { return }
        compact = on
        do { try host.store.setMetadata(on ? "small" : "medium", for: "widget.size") }
        catch { host.fail(error) }
        let frame = panel.frame
        panel.setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height),
                       display: false)
        restoreVisible()
        rememberPosition()
        render()
    }

    func refresh() {
        guard current != nil else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.render() }
        }
    }

    func refreshAppearance() {
        guard isVisible else { return }
        render()
        panel?.displayIfNeeded()
    }

    private func render() {
        guard let host = current, let panel else { return }
        timer?.invalidate()
        timer = nil
        do {
            let limit = compact ? 3 : 5
            let snapshot = try host.store.widgetEntries(tasks: tasks, limit: limit)
            let card = WidgetCard(frame: NSRect(origin: .zero, size: size))
            let owner = host.scope
            card.layoutCard(tasks: tasks, count: snapshot.count, capacity: limit, entries: snapshot.entries) {
                [weak self] event in
                guard let self, let host = self.current, host.scope == owner else { return }
                self.perform(event, host: host)
            }
            panel.contentView = card
            panel.invalidateShadow()
        } catch {
            panel.contentView = nil
            host.fail(error)
        }
    }

    private func perform(_ event: WidgetEvent, host: App) {
        switch event {
        case .tab(let value): setTasks(value)
        case .menu(let sender):
            let owner = host.scope
            let menu = NSMenu()
            for (small, title) in [(true, "小型 · 3 行"), (false, "中型 · 5 行")] {
                menu.addItem(Choice(title, on: compact == small) { [weak self] in
                    guard let self, self.current?.scope == owner else { return }
                    self.setCompact(small)
                })
            }
            menu.addItem(.separator())
            menu.addItem(Choice("隐藏桌面小组件") { [weak self] in
                if self?.current?.scope == owner { self?.hide() }
            })
            sender.show(menu)
        case .create:
            NSApp.activate()
            if tasks { host.newChecklist() } else { host.newNote() }
        case .open(let id):
            do {
                guard let note = try host.store.record(id)?.note, !note.deleted else { render(); return }
                NSApp.activate()
                host.reveal(note)
            } catch { host.fail(error) }
        case .check(let id, let block):
            host.toggleTask(id, block: block)
            render()
        }
    }
}

private enum WidgetEvent {
    case tab(Bool), menu(Pill), create, open(String), check(String, String)
}

@MainActor
private final class WidgetCard: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

    private var count = ""
    private let top: CGFloat = 52
    private var rowCount = 0
    private var rowHeight: CGFloat = 0
    private static let warm = Ink.color(0xFFD054, 0x634B13)
    private static let headerInk = Ink.color(0x402D00, 0xFFF3C2)

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 21, yRadius: 21)
        shape.addClip()
        Ink.paper.setFill()
        bounds.fill()
        let header = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        NSGradient(starting: Ink.color(0xFFDF82, 0x503D14), ending: Self.warm)?.draw(in: header, angle: 0)
        Self.headerInk.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: NSRect(x: 12, y: 10, width: 107, height: 32),
                     xRadius: 16, yRadius: 16).fill()
        (count as NSString).draw(at: NSPoint(x: 129, y: 18),
            withAttributes: [.foregroundColor: Self.headerInk,
                             .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)])
        Ink.line.setFill()
        for i in 1..<max(1,rowCount) {
            NSRect(x: 48, y: top + 5 + rowHeight * CGFloat(i),
                   width: bounds.width - 64, height: 0.5).fill()
        }
        NSColor.labelColor.withAlphaComponent(0.09).setStroke()
        shape.stroke()
    }

    func layoutCard(tasks: Bool, count total: Int, capacity: Int, entries: [Listing],
                    send: @escaping (WidgetEvent) -> Void) {
        let width = bounds.width
        rowHeight = (bounds.height - top - 10) / CGFloat(capacity)
        rowCount = entries.count
        count = total > 999 ? "999+" : String(total)
        for (index, name) in ["备忘", "待办"].enumerated() {
            let on = index == 1
            let selected = tasks == on
            let tab = Pill(name, size: 13) { _ in send(.tab(on)) }
            tab.horizontalPadding = 6
            tab.frame = NSRect(x: 14 + 52 * CGFloat(index), y: 12, width: 51, height: 28)
            tab.tint = selected ? Ink.paper : .clear
            tab.contentTintColor = selected ? Ink.text : Self.headerInk
            tab.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .medium)
            tab.setAccessibilityValue(selected ? "已选择" : "")
            addSubview(tab)
        }
        let menu = Pill("", symbol: "ellipsis", help: "更改尺寸或隐藏", size: 14) { send(.menu($0)) }
        menu.frame = NSRect(x: width - 82, y: 10, width: 32, height: 32)
        menu.contentTintColor = Self.headerInk
        addSubview(menu)
        let add = Pill("", symbol: "plus", help: tasks ? "新建待办" : "新建备忘", size: 15) { _ in send(.create) }
        add.frame = NSRect(x: width - 44, y: 10, width: 32, height: 32)
        add.tint = Ink.paper
        add.contentTintColor = Ink.text
        addSubview(add)

        if entries.isEmpty {
            let button = Pill(tasks ? "新建第一项待办" : "新建第一条备忘",
                              symbol: tasks ? "checklist" : "square.and.pencil") { _ in send(.create) }
            let buttonWidth = min(width - 28, max(166, ceil(button.fittingSize.width)))
            button.frame = NSRect(x: floor((width - buttonWidth) / 2),
                                  y: top + (bounds.height - top - 38) / 2,
                                  width: buttonWidth, height: 38)
            button.tint = Ink.select
            button.contentTintColor = Ink.honey
            addSubview(button)
            return
        }

        for (index, listing) in entries.enumerated() {
            let y = top + 5 + rowHeight * CGFloat(index)
            let id = listing.note.id
            let x: CGFloat = tasks ? 42 : 8
            let row = WidgetRow(frame: NSRect(x: x, y: y + 1, width: width - x - 8, height: rowHeight - 2))
            row.configure(listing) { send(.open(id)) }
            addSubview(row)
            if let task = listing.task {
                let block = task.id
                let title = task.checked ? "标为未完成" : "完成待办"
                let button = TickButton { send(.check(id, block)) }
                button.done = task.checked
                button.toolTip = title
                button.frame = NSRect(x: 9, y: y + (rowHeight - 34) / 2, width: 34, height: 34)
                button.setAccessibilityLabel(title + "，" + task.summary)
                addSubview(button)
            }
        }
    }
}

@MainActor
private final class WidgetRow: NSButton {
    private var actionHandler: (() -> Void)?
    private var heading = ""
    private var detail = ""
    private var checked = false
    private var inset: CGFloat = 6
    private var hovered = false
    private var hoverArea: NSTrackingArea?

    func configure(_ listing: Listing, open: @escaping () -> Void) {
        target = self
        action = #selector(clicked)
        actionHandler = open
        isBordered = false
        title = ""
        let note = listing.note
        if let task = listing.task {
            heading = task.summary.isEmpty ? "待办" : task.summary
            detail = note.title
            checked = task.checked
        } else {
            inset = 40
            heading = note.title
            let date = Date(timeIntervalSince1970: Double(note.modified) / 1000)
            let when = Calendar.current.isDateInToday(date)
                ? date.formatted(.dateTime.hour().minute()) : date.formatted(.dateTime.month().day())
            detail = [when, note.detail.isEmpty ? note.folder : note.detail].filter { !$0.isEmpty }.joined(separator: "  ")
            let badge = NSImageView(frame: NSRect(x: 9, y: (bounds.height - 22) / 2, width: 20, height: 22))
            badge.image = icon(note.pinned ? "pin.fill" : "note.text", note.pinned ? "置顶" : "备忘", size: 15)
            badge.contentTintColor = note.pinned ? Ink.honey : Ink.folder(note.folder)
            addSubview(badge)
        }
        setAccessibilityLabel("打开 " + heading + "，" + detail)
    }

    @objc private func clicked() { actionHandler?() }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let region = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                    owner: self, userInfo: nil)
        hoverArea = region
        addTrackingArea(region)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            (isHighlighted ? Ink.select : Ink.pane).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let width = bounds.width - inset - 10
        let center = bounds.midY
        (heading as NSString).draw(in: NSRect(x: inset, y: center - 18, width: width, height: 19),
            withAttributes: [.foregroundColor: checked ? Ink.muted : Ink.text,
                             .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .paragraphStyle: style,
                             .strikethroughStyle: checked ? NSUnderlineStyle.single.rawValue : 0])
        (detail as NSString).draw(in: NSRect(x: inset, y: center + 3, width: width, height: 16),
            withAttributes: [.foregroundColor: Ink.muted, .paragraphStyle: style,
                             .font: NSFont.systemFont(ofSize: 11.5)])
    }
}
