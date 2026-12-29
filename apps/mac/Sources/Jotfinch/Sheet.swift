import AppKit
import UniformTypeIdentifiers

private final class EditorPlaceholder: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class NoteSheet: Paper {
    let body: BodyView
    private let scroll = NSScrollView()
    private let stamp = label("", 12, Ink.muted)
    private var fullStamp = ""
    private var shortStamp = ""
    private let status = label("已存本机", 11, Ink.muted)
    private let placeholder = EditorPlaceholder(labelWithString:"写下第一行…")
    private var writing = [Tool]()
    private var actions = [Tool]()
    private let separator = Paper(Ink.line)
    var hasSidebar = false {
        didSet { if hasSidebar != oldValue { updateStatus() } }
    }
    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter
    }()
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
    private lazy var versions = Tool("square.grid.2x2","历史版本与导出") { [weak self] sender in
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
        let style = Tool("textformat", "文字样式") { [weak self] sender in self?.formats(sender) }
        let check = Tool("checklist", "核对清单") { [weak self] _ in self?.format(.check) }
        if compact {
            actions = [style,check,Tool("arrow.up.right.square", "在主窗口打开") { [weak self] _ in
                guard let self else { return }
                self.host.reveal(self.note)
            },versions,desk]
        } else {
            writing = [
                style,
                Tool("bold","加粗 (⌘B)") { [weak self] _ in self?.body.mark() },
                Tool("list.bullet","项目符号列表") { [weak self] _ in self?.format(.bullet) },
                Tool("list.number","编号列表") { [weak self] _ in self?.format(.ordered) },
                check,
                Tool("photo","插入图片") { [weak self] _ in self?.pickImage() },
                Tool("arrow.uturn.backward.circle","撤销 (⌘Z)") { [weak self] _ in self?.body.undoEdit() },
                Tool("arrow.uturn.forward.circle","重做 (⇧⌘Z)") { [weak self] _ in self?.body.undoEdit(redo:true) }
            ]
            let move = Tool("folder","移动到文件夹") { [weak self] button in
                guard let self else { return }
                button.show(self.host.folderMenu(for:self))
            }
            actions = [pin,move,trash,versions]
            addSubview(separator)
            addSubview(back)
            addSubview(attach)
            attach.tint = Ink.select
            attach.contentTintColor = Ink.honey
        }
        for tool in writing + actions { addSubview(tool) }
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
        let w = bounds.width, h = bounds.height
        let inset: CGFloat = compact ? 12 : 16
        let step = compact ? 31 : min(41, max(30, floor((w-32)/12)))
        let end = w - (compact ? 12 : 10)
        let right = end - CGFloat(actions.count)*step
        let y = h - (compact ? 34 : 44)
        for (i,tool) in actions.enumerated() {
            tool.frame = NSRect(x:right+CGFloat(i)*step,y:y,width:30,height:30)
        }
        let footer: CGFloat = compact ? 29 : 48
        let header: CGFloat
        let attachWidth: CGFloat
        if compact {
            stamp.frame = NSRect(x:inset,y:h-28,width:max(0,right-inset-4),height:18)
            header = 38
            attachWidth = 0
        } else {
            // Detached editors and the one-column layout keep every action on screen.
            let separate = showsBack || w < 400
            let stride = separate ? min(41, floor((w-22)/8)) : step
            let start = separate ? floor((w-stride*8)/2) : 11
            let toolY = separate ? y-40 : y
            for (i,tool) in writing.enumerated() {
                tool.frame = NSRect(x:start+CGFloat(i)*stride+(i >= 6 ? 8:0),y:toolY,width:30,height:30)
            }
            separator.frame = NSRect(x:start+6*stride+floor((38-stride)/2),y:toolY+6,width:1,height:18)
            back.isHidden = !showsBack
            back.frame = NSRect(x:8,y:y,width:30,height:30)
            header = separate ? 95 : 83
            stamp.alignment = separate ? .left : .center
            let leading: CGFloat = showsBack ? 44 : inset
            stamp.frame = separate
                ? NSRect(x:leading,y:y+6,width:max(0,right-leading-5),height:18)
                : NSRect(x:inset,y:h-79,width:max(0,w-2*inset),height:18)
            let label = stamp.frame.width < 200 ? shortStamp : fullStamp
            if stamp.stringValue != label { stamp.stringValue = label }
            attachWidth = max(106, ceil(attach.fittingSize.width))
            attach.frame = NSRect(x:w-16-attachWidth,y:9,width:attachWidth,height:31)
            let margin = max(28, min(78, floor(w*0.075)))
            if body.textContainerInset.width != margin {
                body.textContainerInset = NSSize(width:margin,height:10)
            }
        }
        scroll.frame = NSRect(x:0,y:footer,width:w,height:max(0,h-header-footer))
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
        let indent = body.blocks.first?.type == .check ? body.listIndent : 0
        placeholder.frame = NSRect(x:body.textContainerInset.width+5+indent,y:scroll.frame.maxY - (compact ? 34:42),
                                   width:max(0,w-2*body.textContainerInset.width-10-indent),height:compact ? 24 : 32)
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        guard compact else { return }
        Ink.line.setFill()
        NSRect(x:12,y:scroll.frame.maxY,width:bounds.width-24,height:1).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow,from:nil)
        if compact && point.y > scroll.frame.maxY { window?.performDrag(with:event) }
        else { window?.makeFirstResponder(body) }
    }

    func setStatus(_ value: String) {
        status.stringValue = value
        status.toolTip = value
        updateStatus()
    }

    private func updateStatus() {
        // Errors and pending changes must remain legible even with the sidebar open.
        status.isHidden = hasSidebar && ["已同步","已存本机","仅存本机"].contains(status.stringValue)
    }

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
        if compact {
            stamp.stringValue = DateFormatter.localizedString(from:date,dateStyle:.none,timeStyle:.short)
        } else {
            let folder = note.deleted ? "最近删除" : note.folder
            let time = Self.timestamp.string(from:date)
            let suffix = folder.isEmpty ? "" : "   │   " + folder
            if fullStamp != time + suffix {
                fullStamp = time + suffix
                shortStamp = String(time.suffix(5)) + suffix
                stamp.toolTip = fullStamp
                needsLayout = true
            }
        }
        pin.image = icon(note.pinned ? "pin.fill" : "pin", "置顶")
        pin.contentTintColor = note.pinned ? Ink.check : Ink.text
        pin.toolTip = note.pinned ? "取消置顶" : "置顶"
        pin.setAccessibilityLabel(pin.toolTip)
        trash.image = icon(note.deleted ? "arrow.uturn.backward" : "trash", note.deleted ? "恢复" : "移至最近删除")
        trash.toolTip = note.deleted ? "恢复" : "移至最近删除"
        trash.setAccessibilityLabel(trash.toolTip)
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
        for tool in writing + actions {
            tool.isEnabled = !note.deleted || tool === trash || tool === versions
        }
        if !note.hasContent && note.rev == 0 { pin.isEnabled = false; trash.isEnabled = false; desk.isEnabled = false }
        versions.isEnabled = note.hasContent || note.rev > 0
        let task = body.blocks.first?.type == .check
        let prompt = task ? "输入待办…" : "写下想法…"
        if placeholder.stringValue != prompt { placeholder.stringValue = prompt; needsLayout = true }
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
