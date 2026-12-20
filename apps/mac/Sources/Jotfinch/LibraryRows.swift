import AppKit

/// The row controls its own highlight. Keep the native table keyboard
/// navigation without painting an extra rectangular selection underneath.
final class PlainRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class LibraryTable: NSTableView {
    var menuAt: ((Int) -> NSMenu?)?
    var activate: ((Int,Int) -> Void)?

    // A selected row can be opened again after navigating back. AppKit's
    // selection-change delegate alone doesn't receive that second click.
    override func mouseDown(with event: NSEvent) {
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
        selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
        activate(index,event.clickCount)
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
            NSColor.white.setStroke()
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
    private lazy var tick = TickButton { [weak self] in self?.toggle?() }
    private var toggle: (() -> Void)?
    private var accent = Ink.check
    var selected = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { false }

    override init(frame: NSRect) {
        super.init(frame:frame)
        [titleLabel,detail,date,pin,tick].forEach { addSubview($0) }
        pin.image = icon("pin.fill","置顶",size:12)
        pin.contentTintColor = Ink.honey
    }
    required init?(coder: NSCoder) { fatalError() }

    func fill(_ entry: Listing, selected: Bool, deleted: Bool, toggle: @escaping () -> Void) {
        self.selected = selected
        self.toggle = toggle
        let note = entry.note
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
        needsLayout = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:5),xRadius:16,yRadius:16)
        (selected ? Ink.select : Ink.card).setFill()
        card.fill()
        accent.setFill()
        NSBezierPath(roundedRect:NSRect(x:15,y:bounds.midY+3,width:3,height:15),xRadius:1.5,yRadius:1.5).fill()
    }

    override func layout() {
        super.layout()
        let x: CGFloat = tick.isHidden ? 26 : 53
        let right = bounds.width - 14
        let mid = bounds.height/2
        tick.frame = NSRect(x:20,y:mid-16,width:31,height:32)
        titleLabel.frame = NSRect(x:x,y:mid,width:max(0,right-x-(pin.isHidden ? 0:19)),height:22)
        pin.frame = NSRect(x:right-14,y:mid+4,width:14,height:14)
        let dateWidth = max(43,ceil(date.intrinsicContentSize.width)+6)
        date.frame = NSRect(x:x,y:mid-21,width:dateWidth,height:18)
        let start = date.frame.maxX+7
        detail.frame = NSRect(x:start,y:mid-21,width:max(0,right-start),height:18)
    }
}

final class FolderRow: NSTableCellView {
    private let name = label("",14,Ink.text,weight:.medium)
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
    private var action: (() -> Void)?
    private lazy var edit = Pill("编辑",help:"编辑文件夹名称") { [weak self] _ in self?.action?() }
    override var isFlipped: Bool { false }

    init(editing: Bool, enabled: Bool, action: @escaping () -> Void) {
        super.init(frame:.zero)
        self.action = action
        edit.title = editing ? "完成" : "编辑"
        edit.isEnabled = enabled
        edit.contentTintColor = Ink.honey
        addSubview(title)
        addSubview(edit)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        title.frame = NSRect(x:11,y:4,width:80,height:19)
        edit.frame = NSRect(x:bounds.width-46,y:1,width:46,height:26)
    }
}
