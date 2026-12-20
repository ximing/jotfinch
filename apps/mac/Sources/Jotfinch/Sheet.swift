import AppKit
import UniformTypeIdentifiers

final class NoteSheet: Paper {
    let body: BodyView
    private let scroll = NSScrollView()
    private let stamp = label("", 12, Ink.muted)
    private let status = label("已存本机", 11, Ink.muted)
    private let placeholder = label("写下第一行…", 25, Ink.muted, weight: .medium)
    private let actions = NSStackView()
    private let compact: Bool
    private let host: App
    let scope: UUID
    var note: Note
    private var pendingRemote: Note?
    private lazy var pin = Tool("pin","置顶") { [weak self] _ in self?.update { $0.pinned.toggle() } }
    private lazy var desk = Tool("rectangle.on.rectangle","贴到桌面") { [weak self] _ in self?.toggleDesktop() }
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
        actions.addArrangedSubview(desk)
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
        let timeWidth = max(0, bounds.width - 3*inset - width)
        stamp.frame = NSRect(x: inset, y: bounds.height - header + (header-18)/2, width: timeWidth, height:18)
        scroll.frame = NSRect(x: 0, y: 29, width: bounds.width, height: max(0, bounds.height-header-29))
        status.frame = NSRect(x:inset,y:8,width:bounds.width - 2*inset,height:15)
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
        for case let tool as Tool in actions.arrangedSubviews {
            tool.isEnabled = !note.deleted || tool === trash
        }
        if !note.hasContent && note.rev == 0 { pin.isEnabled = false; trash.isEnabled = false; desk.isEnabled = false }
        placeholder.isHidden = !(body.string.isEmpty && body.blocks.first?.type == .title)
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
        guard !note.deleted else { return }
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.jpeg,.png,.webP]
        dialog.allowsMultipleSelection = false
        guard dialog.runModal() == .OK, scope == host.scope, let url = dialog.url else { return }
        do {
            let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            guard size > 0 && size <= 10*1024*1024 else { throw Failure.tooLarge }
            let id = newID()
            let data = try Data(contentsOf:url)
            guard let image = CGImageSourceCreateWithData(data as CFData,nil),
                  let raw = CGImageSourceGetType(image), let type = UTType(raw as String),
                  let mime = type.preferredMIMEType, ["image/jpeg","image/png","image/webp"].contains(mime)
            else { throw Failure.tooLarge }
            try host.store.putImage(data,id:id,mime:mime,local:true)
            body.addImage(id)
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
