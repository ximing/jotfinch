import AppKit

/// The row controls its own highlight. Keep the native table keyboard
/// navigation without painting an extra rectangular selection underneath.
final class PlainRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Only live drags from this library can move notes. No IDs, titles, or
/// contents are exposed on the system dragging pasteboard.
final class NoteDrag: NSObject, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("plus.aimo.jotfinch.note-selection")
    let owner: UUID
    let ids: Set<String>
    var finished: (() -> Void)?
    init(owner: UUID, ids: Set<String>) {
        self.owner = owner
        self.ids = ids
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finished?()
    }
}

final class ImageDropPane: Paper {
    var accept: ((NSDraggingInfo,Bool) -> NSDragOperation)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { accept?(sender,false) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !draggingEntered(sender).isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { !(accept?(sender,true) ?? []).isEmpty }
}

final class LibraryTable: NSTableView {
    var menuAt: ((Int) -> NSMenu?)?
    var activate: ((Int,Int) -> Void)?
    var beginNoteDrag: ((IndexSet) -> NoteDrag?)?
    var accept: ((NSDraggingInfo,Int,Bool) -> NSDragOperation)?
    private var anchorRow: Int?
    private var pressed: (index:Int, point:NSPoint)?
    private var activeDrag: NoteDrag?

    override func mouseDown(with event: NSEvent) {
        pressed = nil
        let point = convert(event.locationInWindow,from:nil)
        let index = row(at:point)
        guard index >= 0, let activate else { super.mouseDown(with:event); return }
        if let cell = view(atColumn:0,row:index,makeIfNecessary:true) {
            for case let button as NSButton in cell.subviews where !button.isHidden {
                if button.bounds.contains(button.convert(point,from:self)) {
                    if button.isEnabled { button.mouseDown(with:event) }
                    return
                }
            }
        }
        guard delegate?.tableView?(self,shouldSelectRow:index) != false else { return }
        window?.makeFirstResponder(self)
        if allowsMultipleSelection && event.modifierFlags.contains(.shift) {
            let base = min(numberOfRows-1,max(0,anchorRow ?? selectedRow))
            let run = IndexSet(integersIn:min(index,base)...max(index,base))
            selectRowIndexes(run,byExtendingSelection:event.modifierFlags.contains(.command))
            return
        }
        anchorRow = index
        if allowsMultipleSelection && event.modifierFlags.contains(.command) {
            if isRowSelected(index) { deselectRow(index) }
            else { selectRowIndexes(IndexSet(integer:index),byExtendingSelection:true) }
            return
        }
        if allowsMultipleSelection && beginNoteDrag != nil {
            // Delay collapsing a group or opening a single-column editor until
            // mouse-up, so the entire selection can be dragged onto a folder.
            if !isRowSelected(index) { selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false) }
            pressed = (index,point)
        } else {
            selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
            activate(index,event.clickCount)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressed else { super.mouseUp(with:event); return }
        self.pressed = nil
        let row = row(at:convert(event.locationInWindow,from:nil))
        guard row == pressed.index, row < numberOfRows else { return }
        selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
        activate?(row,event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { super.mouseDragged(with:event); return }
        let point = convert(event.locationInWindow,from:nil)
        guard hypot(point.x-pressed.point.x,point.y-pressed.point.y) >= 4,
              let source = beginNoteDrag?(selectedRowIndexes) else { return }
        self.pressed = nil
        activeDrag = source
        let item = NSPasteboardItem()
        item.setString("move",forType:NoteDrag.type)
        let dragged = NSDraggingItem(pasteboardWriter:item)
        let symbol = icon(source.ids.count > 1 ? "doc.on.doc.fill" : "doc.fill",size:28)
        dragged.setDraggingFrame(NSRect(x:point.x-12,y:point.y-15,width:28,height:32),contents:symbol)
        beginDraggingSession(with:[dragged],event:event,source:source)
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), selectedRow >= 0, let activate {
            activate(selectedRow,1)
        } else { super.keyDown(with:event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at:convert(event.locationInWindow,from:nil))
        return index >= 0 ? menuAt?(index) : nil
    }

    private func handleDrop(_ info: NSDraggingInfo, commit: Bool) -> NSDragOperation {
        let index = row(at:convert(info.draggingLocation,from:nil))
        let operation = accept?(info,index,commit) ?? []
        if commit || operation.isEmpty { setDropRow(-1,dropOperation:.on) }
        else if index >= 0 { setDropRow(index,dropOperation:.on) }
        return operation
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { handleDrop(sender,commit:false) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let event = NSApp.currentEvent, event.window === window { autoscroll(with:event) }
        return handleDrop(sender,commit:false)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { setDropRow(-1,dropOperation:.on) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !handleDrop(sender,commit:false).isEmpty }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { !handleDrop(sender,commit:true).isEmpty }
}

final class TickButton: NSButton {
    private var callback: (() -> Void)?
    var done = false { didSet { needsDisplay = true } }

    convenience init(action: @escaping () -> Void) {
        self.init(frame:.zero)
        callback = action
        target = self
        self.action = #selector(tapped)
        isBordered = false
        title = ""
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func tapped() { callback?() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = NSRect(x:bounds.midX-9,y:bounds.midY-9,width:18,height:18)
        let circle = NSBezierPath(ovalIn:rect)
        if done {
            Ink.check.setFill()
            circle.fill()
            let check = NSBezierPath()
            check.move(to:NSPoint(x:rect.minX+4.5,y:rect.midY))
            check.line(to:NSPoint(x:rect.midX-1,y:rect.midY+(isFlipped ? 3 : -3)))
            check.line(to:NSPoint(x:rect.maxX-4,y:rect.midY+(isFlipped ? -4 : 4)))
            check.lineWidth = 2
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            Ink.checkInk.setStroke()
            check.stroke()
        } else {
            (isHighlighted ? Ink.check : Ink.muted).setStroke()
            circle.lineWidth = 1.5
            circle.stroke()
        }
    }
}

final class NoteRow: NSTableCellView {
    private let titleLabel = label("",16,Ink.text,weight:.semibold)
    private let detail = label("",13,Ink.muted)
    private let date = label("",13,Ink.muted)
    private let pin = NSImageView()
    private let thumbnail = NSImageView()
    private lazy var tick = TickButton { [weak self] in self?.toggle?() }
    private var toggle: (() -> Void)?
    private var accent = Ink.check
    var selected = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { false }

    override init(frame: NSRect) {
        super.init(frame:frame)
        [titleLabel,detail,date,pin,tick,thumbnail].forEach { addSubview($0) }
        pin.image = icon("pin","置顶",size:11)
        pin.contentTintColor = Ink.muted
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 6
        thumbnail.layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func fill(_ entry: Listing, query: String, snippet: String?, cover: NSImage?, selected: Bool, deleted: Bool, toggle: @escaping () -> Void) {
        self.selected = selected
        self.toggle = toggle
        let note = entry.note
        thumbnail.image = cover
        thumbnail.isHidden = cover == nil
        date.isHidden = !query.isEmpty
        accent = Ink.folder(note.folder)
        pin.isHidden = !note.pinned
        let time = Date(timeIntervalSince1970:Double(note.modified)/1000)
        if Calendar.current.isDateInToday(time) {
            date.stringValue = time.formatted(.dateTime.hour(.twoDigits(amPM:.omitted)).minute(.twoDigits))
        } else {
            let parts = Calendar.current.dateComponents([.month,.day],from:time)
            date.stringValue = "\(parts.month ?? 1)月\(parts.day ?? 1)日"
        }
        tick.isHidden = entry.task == nil
        tick.isEnabled = !deleted
        if let task = entry.task {
            let title = task.summary.isEmpty ? "未命名待办" : task.summary
            titleLabel.attributedStringValue = NSAttributedString(string:title,attributes:[
                .foregroundColor:task.checked ? Ink.muted : Ink.text,
                .font:NSFont.systemFont(ofSize:15,weight:.medium),
                .strikethroughStyle:task.checked ? NSUnderlineStyle.single.rawValue : 0
            ])
            tick.done = task.checked
            tick.setAccessibilityLabel((task.checked ? "取消完成 " : "完成 ") + title)
            detail.stringValue = note.title
            toolTip = "查看原文 · " + note.title
        } else {
            titleLabel.stringValue = note.title
            detail.stringValue = note.detail.isEmpty ? Folder.named(note.folder).name : note.detail
            toolTip = note.title
        }
        if !query.isEmpty {
            if let snippet { detail.stringValue = snippet }
            for field in [titleLabel,detail] {
                let content = NSMutableAttributedString(attributedString:field.attributedStringValue)
                let match = (content.string as NSString).range(of:query,options:[.caseInsensitive,.diacriticInsensitive])
                if match.location != NSNotFound {
                    content.addAttribute(.backgroundColor,value:Ink.highlight,range:match)
                    content.addAttribute(.foregroundColor,value:Ink.text,range:match)
                    field.attributedStringValue = content
                }
            }
        }
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:5),xRadius:16,yRadius:16)
        (selected ? Ink.select : Ink.card).setFill()
        card.fill()
        guard tick.isHidden else { return }
        accent.setFill()
        NSBezierPath(roundedRect:NSRect(x:15,y:bounds.midY+3,width:3,height:15),xRadius:1.5,yRadius:1.5).fill()
    }

    override func layout() {
        super.layout()
        let x: CGFloat = tick.isHidden ? 26 : 53
        let right = bounds.width - 14 - (thumbnail.isHidden ? 0 : 69)
        let mid = bounds.height/2
        thumbnail.frame = NSRect(x:bounds.width-73,y:mid-22,width:60,height:44)
        tick.frame = NSRect(x:20,y:mid-16,width:31,height:32)
        titleLabel.frame = NSRect(x:x,y:mid,width:max(0,right-x-(pin.isHidden ? 0:19)),height:22)
        pin.frame = NSRect(x:right-14,y:mid+4,width:14,height:14)
        let dateWidth = ceil(date.intrinsicContentSize.width)+7
        date.frame = NSRect(x:x,y:mid-21,width:dateWidth,height:18)
        let start = date.isHidden ? x : date.frame.maxX+2
        detail.frame = NSRect(x:start,y:mid-21,width:max(0,right-start),height:18)
    }
}

final class FolderRow: NSTableCellView {
    private let name = label("",15,Ink.text,weight:.medium)
    private let total = label("",13,Ink.muted)
    private let sign = NSImageView()
    private lazy var edit = Pill("",symbol:"pencil",help:"重命名文件夹") { [weak self] _ in self?.rename?() }
    private var rename: (() -> Void)?
    private var selected = false
    override var isFlipped: Bool { false }

    override init(frame:NSRect) {
        super.init(frame:frame)
        total.alignment = .right
        edit.contentTintColor = Ink.honey
        [name,total,sign,edit].forEach { addSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func fill(_ folder: Folder, total: Int, selected: Bool, rename: (() -> Void)?) {
        self.rename = rename
        self.selected = selected
        self.total.stringValue = String(total)
        self.total.isHidden = rename != nil
        edit.isHidden = rename == nil
        name.stringValue = folder.name
        toolTip = folder.name
        let glyph: String
        sign.contentTintColor = Ink.muted
        switch folder {
        case .all: glyph = "doc.text"
        case .pinned: glyph = "pin"
        case .trash: glyph = "trash"
        case let .named(value): glyph = "folder"; sign.contentTintColor = Ink.folder(value)
        }
        sign.image = icon(glyph,folder.name,size:17)
        needsDisplay = true
        needsLayout = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if selected {
            Ink.select.setFill()
            NSBezierPath(roundedRect:bounds.insetBy(dx:0,dy:1),xRadius:14,yRadius:14).fill()
        }
    }
    override func layout() {
        super.layout()
        sign.frame = NSRect(x:10,y:bounds.midY-11,width:23,height:22)
        let width = max(32,ceil(total.intrinsicContentSize.width))
        name.frame = NSRect(x:41,y:bounds.midY-10,width:max(0,bounds.width-54-width),height:20)
        total.frame = NSRect(x:bounds.width-10-width,y:bounds.midY-9,width:width,height:18)
        edit.frame = NSRect(x:bounds.width-37,y:bounds.midY-15,width:30,height:30)
    }
}

final class FolderHeading: NSTableCellView {
    private let title = label("文件夹",12,Ink.muted,weight:.medium)
    private let edit: Pill
    private let create: Pill
    override var isFlipped: Bool { false }

    init(editing: Bool, canEdit: Bool, add: @escaping () -> Void, toggleEditing: @escaping () -> Void) {
        edit = Pill(editing ? "完成" : "编辑",help:editing ? "完成编辑" : "编辑文件夹名称") { _ in toggleEditing() }
        create = Pill("",symbol:"folder.badge.plus",help:"新建文件夹") { _ in add() }
        super.init(frame:.zero)
        edit.isHidden = !canEdit
        edit.horizontalPadding = 6
        edit.contentTintColor = editing ? Ink.honey : Ink.muted
        create.contentTintColor = Ink.honey
        addSubview(title)
        addSubview(edit)
        addSubview(create)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        create.frame = NSRect(x:bounds.width-32,y:0,width:30,height:28)
        edit.frame = NSRect(x:create.frame.minX-46,y:0,width:44,height:28)
        title.frame = NSRect(x:11,y:4,width:max(0,edit.frame.minX-16),height:19)
    }
}
