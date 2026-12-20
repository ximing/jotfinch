import AppKit

final class NoteRow: NSTableCellView {
    private let titleLabel = label("", 14, Ink.text,weight: .semibold)
    private let detail = label("", 12, Ink.muted)
    private let date = label("", 11, Ink.muted)
    private let folder = label("", 11, Ink.muted)
    private let pin = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        [titleLabel,detail,date,folder,pin].forEach { addSubview($0) }
        pin.image = icon("pin.fill","置顶",size: 11)
        pin.contentTintColor = Ink.honey
    }
    required init?(coder: NSCoder) { fatalError() }
    func fill(_ item: Summary) {
        titleLabel.stringValue = item.title
        detail.stringValue = item.detail.isEmpty ? "没有附加文字" : item.detail
        let time = Date(timeIntervalSince1970: Double(item.modified)/1000)
        let today = Calendar.current.isDateInToday(time)
        date.stringValue = DateFormatter.localizedString(from:time, dateStyle:today ? .none:.short,timeStyle:today ? .short:.none)
        folder.stringValue = item.folder.isEmpty ? "未分类" : item.folder
        pin.isHidden = !item.pinned
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let x: CGFloat = 14
        titleLabel.frame = NSRect(x:x,y:48,width:bounds.width-52,height:19)
        pin.frame = NSRect(x:bounds.width-30,y:50,width:14,height:14)
        detail.frame = NSRect(x:x,y:27,width:bounds.width-x*2,height:17)
        date.frame = NSRect(x:x,y:7,width:90,height:15)
        folder.alignment = .right
        folder.frame = NSRect(x:105,y:7,width:bounds.width-119,height:15)
    }
}

private final class WarmRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        Ink.select.setFill()
        NSBezierPath(roundedRect:bounds.insetBy(dx:4,dy:1), xRadius:9,yRadius:9).fill()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class Library: Paper, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate {
    let editor: NoteSheet
    let host: App
    var filter = Folder.all
    private let sidebar = Paper(Ink.sidebar)
    private let list = Paper(Ink.pane)
    private let brand = label("Jotfinch", 18, Ink.text,weight:.semibold)
    private let section = label("文件夹",11,Ink.muted,weight:.medium)
    private let listTitle = label("", 14, Ink.text,weight:.semibold)
    private let empty = label("没有备忘录", 13, Ink.muted)
    private let search = NSSearchField(frame:.zero)
    private let folders = NSTableView()
    let items = NSTableView()
    private let leftScroll = NSScrollView()
    private let middleScroll = NSScrollView()
    private var locations = [Folder]()
    private var notes = [Summary]()
    private var blocked = false
    private lazy var collapse = Tool("sidebar.left","显示或隐藏文件夹") { [weak self] _ in
        guard let self else { return }
        self.sidebar.isHidden.toggle()
        self.needsLayout = true
    }
    private lazy var settings: NSButton = {
        let button = NSButton(title:host.profile?.user.display ?? "统一登录", target:host, action:#selector(App.configure))
        button.image = icon("person.crop.circle",size:16)
        button.imagePosition = .imageLeading
        button.isBordered = false
        button.contentTintColor = Ink.honey
        button.font = .systemFont(ofSize:13,weight:.medium)
        button.alignment = .left
        button.cell?.lineBreakMode = .byTruncatingTail
        button.toolTip = host.profile?.user.email ?? "通过系统浏览器登录"
        return button
    }()
    private lazy var create = Tool("square.and.pencil","新建备忘录   ⌘N") { [weak self] _ in self?.new() }

    init(host: App) {
        self.host = host
        editor = NoteSheet(host:host,compact:false)
        super.init(frame:.zero)
        [sidebar,list,editor].forEach { $0.clipsToBounds = true; addSubview($0) }
        [brand,section,leftScroll,settings].forEach { sidebar.addSubview($0) }
        [middleScroll,search,listTitle,empty,collapse,create].forEach { list.addSubview($0) }
        collapse.contentTintColor = Ink.muted
        create.contentTintColor = Ink.honey
        search.placeholderString = "搜索备忘录"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.focusRingType = .none
        empty.alignment = .center
        for (table,scroll) in [(items,middleScroll),(folders,leftScroll)] {
            table.headerView = nil
            table.addTableColumn(NSTableColumn(identifier:NSUserInterfaceItemIdentifier("row")))
            table.rowHeight = table === items ? 77 : 34
            table.style = .plain
            table.intercellSpacing = .zero
            table.delegate = self
            table.dataSource = self
            table.backgroundColor = .clear
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            table.focusRingType = .none
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.documentView = table
        }
        items.target = self
        items.doubleAction = #selector(popout)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let left: CGFloat = sidebar.isHidden ? 0 : 174
        let mid: CGFloat = 265
        let h = bounds.height
        let w = bounds.width
        sidebar.frame = NSRect(x:0,y:0,width:174,height:h)
        list.frame = NSRect(x:left,y:0,width:mid,height:h)
        editor.frame = NSRect(x:left+mid,y:0,width:w-left-mid,height:h)
        brand.frame = NSRect(x:20,y:h-43,width:140,height:26)
        section.frame = NSRect(x:20,y:h-84,width:140,height:18)
        leftScroll.frame = NSRect(x:6,y:53,width:162,height:h-146)
        settings.frame = NSRect(x:16,y:12,width:144,height:30)
        collapse.frame = NSRect(x:10,y:h-43,width:30,height:30)
        listTitle.frame = NSRect(x:48,y:h-38,width:159,height:21)
        create.frame = NSRect(x:mid-44,y:h-43,width:30,height:30)
        search.frame = NSRect(x:15,y:h-85,width:mid-30,height:26)
        middleScroll.frame = NSRect(x:6,y:0,width:mid-12,height:h-99)
        empty.frame = NSRect(x:0,y:h*0.54,width:mid,height:21)
        folders.tableColumns.first?.width = leftScroll.contentSize.width
        items.tableColumns.first?.width = middleScroll.contentSize.width
    }

    func reload(selectFirst: Bool = false) {
        blocked = true
        defer { blocked = false }
        do {
            var names = try host.store.folders()
            if case let .named(name) = filter, !name.isEmpty, !names.contains(name) { names.append(name) }
            locations = [.all,.named("")] + names.map { .named($0) } + [.trash]
            folders.reloadData()
            folders.selectRowIndexes(IndexSet(integer: locations.firstIndex(of:filter) ?? 0),byExtendingSelection:false)
            notes = try host.store.summaries(filter, search:search.stringValue)
            listTitle.stringValue = filter.name + "  " + String(notes.count)
            empty.isHidden = !notes.isEmpty
            items.reloadData()
            if !selectFirst, let position = notes.firstIndex(where: { $0.id == editor.note.id }) {
                items.selectRowIndexes(IndexSet(integer:position),byExtendingSelection:false)
            } else if selectFirst, let id = notes.first?.id, let n = try host.store.record(id)?.note {
                editor.present(n)
                items.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
            } else {
                items.deselectAll(nil)
                if selectFirst { editor.present(blank()) }
            }
        } catch { host.fail(error) }
    }

    private func blank() -> Note {
        if case let .named(name) = filter { return Note(folder:name) }
        return Note()
    }

    func new() {
        if filter == .trash { filter = .all }
        search.stringValue = ""
        editor.present(blank())
        reload()
        window?.makeFirstResponder(editor.body)
    }

    func reveal(_ note: Note) {
        filter = note.deleted ? .trash : .all
        search.stringValue = ""
        editor.present(note)
        reload()
        if items.selectedRow >= 0 { items.scrollRowToVisible(items.selectedRow) }
        window?.makeFirstResponder(editor.body)
    }

    func focusSearch() { window?.makeFirstResponder(search) }

    func controlTextDidChange(_ obj: Notification) { reload(selectFirst:true) }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === items ? notes.count : locations.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { WarmRow() }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if tableView === items {
            let id = NSUserInterfaceItemIdentifier("note")
            let cell = items.makeView(withIdentifier:id, owner:self) as? NoteRow ?? NoteRow(frame:.zero)
            cell.identifier = id
            cell.fill(notes[row])
            return cell
        }
        let folder = locations[row]
        let glyph: String
        switch folder {
        case .all: glyph = "tray.full"
        case .named: glyph = "folder"
        case .trash: glyph = "trash"
        }
        let sign = NSImageView(image:icon(glyph,folder.name,size:14))
        sign.contentTintColor = Ink.honey
        let stack = NSStackView(views:[sign,label(folder.name,13)])
        stack.orientation = .horizontal
        stack.spacing = 9
        stack.edgeInsets = NSEdgeInsets(top:0,left:12,bottom:0,right:8)
        return stack
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !blocked, let view = notification.object as? NSTableView, view.selectedRow >= 0 else { return }
        if view === folders {
            guard view.selectedRow < locations.count else { return }
            filter = locations[view.selectedRow]
            reload(selectFirst:true)
        } else if view.selectedRow < notes.count {
            do {
                if let record = try host.store.record(notes[view.selectedRow].id) { editor.present(record.note) }
            } catch { host.fail(error) }
        }
    }

    @objc func popout() { if items.clickedRow >= 0 { host.float(editor.note) } }
}
