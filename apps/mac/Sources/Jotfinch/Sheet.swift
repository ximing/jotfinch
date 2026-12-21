import AppKit
import UniformTypeIdentifiers

private final class EditorPlaceholder: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class NoteSheet: Paper {
    let body: BodyView
    private let scroll = NSScrollView()
    private let stamp = label("", 12, Ink.muted)
    private let status = label("已存本机", 11, Ink.muted)
    private let placeholder = EditorPlaceholder(labelWithString:"写下第一行…")
    private let actions = NSStackView()
    private let compact: Bool
    private unowned let host: App
    let scope: UUID
    var note: Note
    private var pendingRemote: Note?
    var goBack: (() -> Void)?
    var showsBack = false { didSet { if oldValue != showsBack { needsLayout = true } } }
    private lazy var back = Tool("chevron.left","返回列表") { [weak self] _ in self?.goBack?() }
    private lazy var attach = Pill("贴到桌面",symbol:"rectangle.on.rectangle") { [weak self] _ in
        self?.toggleDesktop()
    }
    private lazy var pin = Tool("pin","置顶") { [weak self] _ in self?.update { $0.pinned.toggle() } }
    private lazy var desk = Tool("rectangle.on.rectangle","贴到桌面") { [weak self] _ in self?.toggleDesktop() }
    private lazy var versions = Tool("clock.arrow.circlepath","历史版本与导出") { [weak self] sender in
        guard let self else { return }
        let menu = NSMenu()
        menu.addItem(Choice("历史版本…") { [weak self] in
            if let self, self.scope == self.host.scope { self.host.openHistory(self.note) }
        })
        menu.addItem(Choice("导出为 Markdown…") { [weak self] in
            if let self, self.scope == self.host.scope { self.host.exportNotes([self.note]) }
        })
        sender.show(menu)
    }
    private lazy var trash = Tool("trash","移至最近删除") { [weak self] _ in self?.update { $0.deleted.toggle() } }

    init(host: App, compact: Bool) {
        self.host = host
        self.scope = host.scope
        self.compact = compact
        self.body = BodyView.create(compact: compact)
        self.note = Note()
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = body
        addSubview(scroll)
        addSubview(stamp)
        addSubview(status)
        addSubview(placeholder)
        placeholder.textColor = .placeholderTextColor
        placeholder.isSelectable = false
        if compact { placeholder.font = .systemFont(ofSize: 18) }
        actions.orientation = .horizontal
        actions.spacing = compact ? 1 : 5
        if !compact { actions.addArrangedSubview(pin) }
        actions.addArrangedSubview(Tool("textformat", "文字样式") { [weak self] sender in self?.formats(sender) })
        actions.addArrangedSubview(Tool("checklist", "核对清单") { [weak self] _ in self?.format(.check) })
        if !compact {
            actions.addArrangedSubview(Tool("photo", "插入图片") { [weak self] _ in self?.pickImage() })
            actions.addArrangedSubview(Tool("folder", "移动到文件夹") { [weak self] button in
                guard let self else { return }
                button.show(self.host.folderMenu(for:self))
            })
        } else {
            actions.addArrangedSubview(Tool("arrow.up.right.square", "在主窗口打开") { [weak self] _ in
                guard let self else { return }
                self.host.reveal(self.note)
            })
        }
        actions.addArrangedSubview(versions)
        if compact { actions.addArrangedSubview(desk) }
        else {
            addSubview(back)
            addSubview(attach)
            attach.tint = Ink.select
            attach.contentTintColor = Ink.honey
        }
        if !compact { actions.addArrangedSubview(trash) }
        addSubview(actions)
        body.onChange = { [weak self] blocks in self?.update { $0.blocks = blocks } }
        body.onCommit = { [weak self] in
            guard let self else { return }
            self.host.sync.wake()
            if let pending = self.pendingRemote, !self.body.hasMarkedText() {
                self.pendingRemote = nil
                self.present(pending)
            }
        }
        body.importImages = { [weak self] board in
            guard let self, self.scope == self.host.scope, !self.note.deleted else { return [] }
            return try ImageImport.importImages(from:board,into:self.host.store)
        }
        body.importFailed = { [weak self] error in
            // Let the dragging session finish before presenting a modal alert.
            DispatchQueue.main.async {
                guard let self, self.scope == self.host.scope else { return }
                self.host.fail(error)
            }
        }
        body.loadImage = { [weak self] id in
            guard let self, self.scope == self.host.scope, let url = try? self.host.store.imageURL(id) else { return nil }
            if FileManager.default.fileExists(atPath:url.path) { return url }
            self.host.sync.want(id)
            return nil
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let header: CGFloat = compact ? 38 : 54
        let inset: CGFloat = compact ? 12 : 22
        let width = actions.fittingSize.width
        actions.frame = NSRect(x: bounds.width-inset-width, y: bounds.height - header + (header-30)/2, width: width, height: 30)
        let leading = showsBack ? 46 : inset
        let footer: CGFloat = compact ? 29 : 48
        let attachWidth: CGFloat
        if !compact {
            back.isHidden = !showsBack
            back.frame = NSRect(x:8,y:bounds.height-header+(header-30)/2,width:30,height:30)
            attachWidth = max(106, ceil(attach.fittingSize.width))
            attach.frame = NSRect(x:bounds.width-16-attachWidth,y:9,width:attachWidth,height:31)
        } else {
            attachWidth = 0
        }
        let timeWidth = max(0,bounds.width-leading-width-inset-5)
        stamp.isHidden = timeWidth < 94 && !compact
        stamp.frame = NSRect(x:leading, y: bounds.height - header + (header-18)/2, width: timeWidth, height:18)
        scroll.frame = NSRect(x:0,y:footer,width:bounds.width,height:max(0,bounds.height-header-footer))
        // NSTextView starts at a nonzero intrinsic width while its clip view
        // is still zero-sized. Fit it explicitly on every column transition.
        let clip = scroll.contentView
        if body.minSize.height != clip.bounds.height {
            body.minSize = NSSize(width:0,height:clip.bounds.height)
        }
        if clip.bounds.width > 0, body.frame.width != clip.bounds.width {
            body.setFrameSize(NSSize(width:clip.bounds.width,height:body.frame.height))
        }
        body.fitImages()
        if clip.bounds.minX != 0 { clip.scroll(to:NSPoint(x:0,y:clip.bounds.minY)) }
        let statusRight = compact ? inset : (16 + attachWidth + 10)
        status.frame = NSRect(x:inset,y:(footer-16)/2,width:max(0,bounds.width-inset-statusRight),height:16)
        placeholder.frame = NSRect(x: body.textContainerInset.width+5, y:scroll.frame.maxY - (compact ? 34:50), width:bounds.width-80,height:compact ? 24 : 32)
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        NSColor.separatorColor.withAlphaComponent(0.35).setFill()
        NSRect(x: compact ? 12:18, y:scroll.frame.maxY, width:bounds.width-(compact ? 24:36), height:1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow,from:nil)
        if compact && point.y > scroll.frame.maxY { window?.performDrag(with:event) }
        else { window?.makeFirstResponder(body) }
    }

    func setStatus(_ value: String) { status.stringValue = value }

    func present(_ n: Note) {
        let changed = n.id != note.id
        if changed && scope == host.scope { host.store.leaveNote(note.id) }
        if body.hasMarkedText() {
            if !changed { pendingRemote = n; return }
            // Finish composing into the original document before switching notes.
            body.unmarkText()
        }
        pendingRemote = nil
        if changed || n.blocks != body.blocks { body.load(n.blocks, reset: changed) }
        note = n
        updateToolbar()
    }

    func updateToolbar() {
        body.isEditable = !note.deleted
        let date = Date(timeIntervalSince1970: Double(note.updatedAt)/1000)
        stamp.stringValue = DateFormatter.localizedString(from: date, dateStyle: compact ? .none : .short, timeStyle:.short)
        pin.image = icon(note.pinned ? "pin.fill" : "pin", "置顶")
        pin.contentTintColor = note.pinned ? Ink.honey : Ink.text
        trash.image = icon(note.deleted ? "arrow.uturn.backward" : "trash", note.deleted ? "恢复" : "移至最近删除")
        trash.toolTip = note.deleted ? "恢复" : "移至最近删除"
        let onDesk = host.panels[note.id] != nil
        desk.contentTintColor = onDesk ? Ink.honey : Ink.text
        desk.image = icon(compact ? "xmark" : (onDesk ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle"))
        desk.toolTip = onDesk ? "从桌面移除" : "贴到桌面"
        if !compact {
            let nextTitle = onDesk ? "从桌面移除" : "贴到桌面"
            let titleChanged = attach.title != nextTitle
            attach.title = nextTitle
            attach.image = icon(onDesk ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle",size:14)
            attach.isEnabled = !note.deleted && note.hasContent
            if titleChanged { needsLayout = true }
        }
        for case let tool as Tool in actions.arrangedSubviews {
            tool.isEnabled = !note.deleted || tool === trash || tool === versions
        }
        if !note.hasContent && note.rev == 0 { pin.isEnabled = false; trash.isEnabled = false; desk.isEnabled = false }
        versions.isEnabled = note.hasContent || note.rev > 0
        let task = body.blocks.first?.type == .check
        placeholder.stringValue = task ? "输入待办…" : "写下第一行…"
        placeholder.font = .systemFont(ofSize:task ? (compact ? 14 : 16) : (compact ? 18 : 25),weight:.medium)
        placeholder.isHidden = !body.string.isEmpty || !(task || body.blocks.first?.type == .title)
    }

    func update(_ edit: (inout Note) -> Void) {
        guard scope == host.scope else { return }
        if let pending = pendingRemote {
            pendingRemote = nil
            if pending.blocks != note.blocks && note.id == pending.id {
                note = note.conflictCopy(deletedAtRemote: pending.deleted)
            } else { note = pending }
        }
        edit(&note)
        note.updatedAt = nowMillis()
        updateToolbar()
        host.save(note, source:self)
    }

    func toggleDesktop() { if !note.deleted { host.desktop(note) } }
    func format(_ kind: Block.Kind) {
        window?.makeFirstResponder(body)
        body.formatBlock(kind)
    }

    private func formats(_ sender: Tool) {
        let menu = NSMenu()
        let items: [(String,Block.Kind)] = [
            ("大标题",.title), ("小标题",.heading), ("正文",.text),
            ("项目符号列表",.bullet), ("编号列表",.ordered), ("核对清单",.check)]
        for (text,type) in items {
            menu.addItem(Choice(text) { [weak self] in self?.format(type) })
        }
        menu.addItem(.separator())
        menu.addItem(Choice("加粗   ⌘B") { [weak self] in self?.body.mark() })
        for (text,size) in [("小号",Run.Size.s),("标准",.m),("大号",.l)] {
            menu.addItem(Choice(text) { [weak self] in self?.body.mark(size:size) })
        }
        sender.show(menu)
    }

    func pickImage() {
        guard scope == host.scope, !note.deleted, body.isEditable else { return }
        if body.hasMarkedText() { body.unmarkText() }
        let target = note.id
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = ImageImport.fileTypes
        dialog.allowsMultipleSelection = true
        guard dialog.runModal() == .OK, scope == host.scope, target == note.id,
              !note.deleted, body.isEditable, !body.hasMarkedText() else { return }
        do {
            let ids = try ImageImport.importFiles(dialog.urls,into:host.store)
            if body.addImages(ids,replacing:body.selectedRange()) { window?.makeFirstResponder(body) }
        } catch { host.fail(error) }
    }
}

final class Sticky: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func restoreVisible() {
        if NSScreen.screens.contains(where: {
            let portion = $0.visibleFrame.intersection(frame)
            return portion.width > 140 && portion.height > 80 && portion.maxY > frame.maxY - 30
        }) { return }
        if let screen = NSScreen.main?.visibleFrame {
            setFrameTopLeftPoint(NSPoint(x:screen.maxX-frame.width-24,y:screen.maxY-24))
        }
    }
}
