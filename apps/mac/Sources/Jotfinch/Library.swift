import AppKit
import ImageIO

private final class Shade: Paper {
    var closeDrawer: (() -> Void)?
    override func mouseDown(with event: NSEvent) { closeDrawer?() }
}

final class Library: Paper, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate {
    let editor: NoteSheet
    private unowned let host: App
    private(set) var filter = Folder.all
    private(set) var tasks = false
    private(set) var creating = false
    private(set) var drawer = false
    private var editingFolders = false
    private var detail = false
    private var selectedTask: String?
    private var blocked = false
    private var hiddenSidebar = false
    private var single: Bool { bounds.width < 680 }
    private var wide: Bool { bounds.width >= 920 && !hiddenSidebar }
    var editorVisible: Bool { !drawer && (!single || detail) }

    private let sidebar = Paper(Ink.sidebar)
    private let divider = Paper(Ink.line)
    private let list = ImageDropPane(Ink.pane)
    private let shade = Shade(NSColor.black.withAlphaComponent(0.2))
    private let brand = label("Jotfinch",19,Ink.text,weight:.semibold)
    private let listTitle = label("",25,Ink.text,weight:.bold)
    private let count = label("",13,Ink.muted)
    private let empty = label("",14,Ink.muted)
    private let searchBar = RoundedPaper(Ink.pill)
    private let modes = RoundedPaper(Ink.pill)
    private let search = NSSearchField(frame:.zero)
    private let folders = LibraryTable()
    let items = LibraryTable()
    private let leftScroll = NSScrollView()
    private let middleScroll = NSScrollView()
    private var locations = [Folder?]()
    private var counts = [Folder:Int]()
    private(set) var entries = [Listing]()

    private lazy var closeDrawer = Pill("",symbol:"sidebar.left",help:"关闭文件夹",size:16) { [weak self] _ in
        self?.setDrawer(false)
    }
    private lazy var collapse = Pill("",symbol:"sidebar.left",help:"显示或隐藏文件夹",size:16) { [weak self] _ in
        guard let self else { return }
        if self.bounds.width >= 920 {
            self.hiddenSidebar.toggle()
            self.setDrawer(false)
        } else { self.setDrawer(!self.drawer) }
    }
    private lazy var options = Pill("",symbol:"ellipsis",help:"更多操作",size:17) { [weak self] sender in
        guard let self else { return }
        sender.show(self.optionsMenu())
    }
    private lazy var memos = Pill("备忘",size:14) { [weak self] _ in self?.showTasks(false) }
    private lazy var todos = Pill("待办",size:14) { [weak self] _ in self?.showTasks(true) }
    private lazy var settings = Pill(host.profile?.user.display ?? "统一登录",symbol:"person.crop.circle",
                                    help:"账号与同步") { [weak self] _ in self?.host.configure() }
    private lazy var create = Pill("",symbol:"plus",help:"新建备忘录",size:22) { [weak self] _ in
        guard let self else { return }
        self.new(checklist:self.tasks)
    }
    private lazy var addFolder = Pill("新建文件夹",symbol:"folder.badge.plus",size:14) { [weak self] _ in
        self?.makeFolder()
    }
    private lazy var widget = Pill("添加桌面小组件",symbol:"square.grid.2x2",size:14) { [weak self] _ in
        self?.host.toggleWidget()
    }
    private lazy var desktops = Pill("桌面便签",symbol:"rectangle.on.rectangle") { [weak self] button in
        guard let self else { return }
        button.show(self.host.desktopMenu())
    }

    // Lifetime is exactly one library/account. Decode only visible photo cards,
    // never full-size attachments, and let AppKit reclaim this cache on demand.
    private let covers: NSCache<NSString,NSImage> = {
        let cache = NSCache<NSString,NSImage>()
        cache.countLimit = 36
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    private func cover(for entry: Listing) -> NSImage? {
        guard entry.task == nil, entry.note.title == "图片",
              let block = try? host.store.record(entry.note.id)?.note.blocks.first(where:{ !$0.summary.isEmpty }),
              block.type == .image, let id = block.attachmentId else { return nil }
        if let cached = covers.object(forKey:id as NSString) { return cached }
        guard let url = try? host.store.imageURL(id), FileManager.default.fileExists(atPath:url.path) else {
            host.sync.want(id)
            return nil
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:128
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
        covers.setObject(image,forKey:id as NSString,cost:cg.bytesPerRow * cg.height)
        return image
    }

    func refreshCovers() {
        let visible = items.rows(in:items.visibleRect)
        if visible.location != NSNotFound && visible.length > 0 {
            items.reloadData(forRowIndexes:IndexSet(integersIn:visible.location..<NSMaxRange(visible)),
                             columnIndexes:IndexSet(integer:0))
        }
    }

    private var selectedIDs = Set<String>()
    private lazy var moveSelection = Pill("移动所选",help:"批量移动备忘") { [weak self] sender in
        guard let self else { return }
        sender.show(self.moveMenu(for:self.selectedIDs))
    }

    private func updateSelection() {
        selectedIDs = tasks ? [] : ids(at:items.selectedRowIndexes)
        let batch = selectedIDs.count > 1
        create.isHidden = batch
        moveSelection.isHidden = !batch
        count.stringValue = batch ? "已选 \(selectedIDs.count) 条备忘" : (tasks
            ? "\(entries.count) 项待办 · \(entries.filter { $0.task?.checked == true }.count) 项已完成"
            : "\(entries.count) 条备忘")
        refreshHighlight()
    }

    private func ids(at rows: IndexSet) -> Set<String> {
        Set(rows.compactMap { entries.indices.contains($0) ? entries[$0].note.id : nil })
    }

    private func moveMenu(for ids: Set<String>) -> NSMenu {
        let menu = NSMenu()
        for name in [""] + ((try? host.store.folders()) ?? []) {
            menu.addItem(Choice(Folder.named(name).name) { [weak self] in self?.move(ids,to:name) })
        }
        menu.addItem(.separator())
        menu.addItem(Choice("新建文件夹…") { [weak self] in
            guard let self, let name = self.host.promptFolder() else { return }
            self.move(ids,to:name)
        })
        return menu
    }

    private func batchMenu() -> NSMenu {
        let menu = NSMenu()
        let ids = selectedIDs
        let move = NSMenuItem(title:"移动 \(ids.count) 条备忘到",action:nil,keyEquivalent:"")
        move.submenu = moveMenu(for:ids)
        menu.addItem(move)
        menu.addItem(Choice("导出所选备忘…") { [weak self] in
            guard let self, self.editor.scope == self.host.scope else { return }
            let notes = self.entries.filter { ids.contains($0.note.id) }
                .compactMap { try? self.host.store.record($0.note.id)?.note }
            if !notes.isEmpty { self.host.exportNotes(notes) }
        })
        return menu
    }

    private func move(_ ids: Set<String>, to name: String) {
        guard editor.scope == host.scope else { return }
        do {
            try host.moveNotes(ids,to:name)
            selectedIDs = []
            select(.named(name))
        } catch { host.fail(error) }
    }

    private func prepareDrops() {
        moveSelection.tint = Ink.select
        moveSelection.contentTintColor = Ink.honey
        moveSelection.isHidden = true
        list.addSubview(moveSelection)
        list.registerForDraggedTypes(ImageImport.readableTypes)
        items.registerForDraggedTypes(ImageImport.readableTypes)
        folders.registerForDraggedTypes([NoteDrag.type] + ImageImport.readableTypes)
        list.accept = { [weak self] info,commit in
            guard let self else { return [] }
            return self.acceptImages(info,into:self.filter,commit:commit)
        }
        items.accept = { [weak self] info,_,commit in
            guard let self else { return [] }
            return self.acceptImages(info,into:self.filter,commit:commit)
        }
        items.beginNoteDrag = { [weak self] rows in
            guard let self, !self.tasks, self.filter != .trash else { return nil }
            let ids = self.ids(at:rows)
            guard !ids.isEmpty else { return nil }
            let payload = NoteDrag(owner:self.host.scope,ids:ids)
            if !self.wide {
                self.setDrawer(true)
                payload.finished = { [weak self] in self?.setDrawer(false) }
            }
            return payload
        }
        folders.accept = { [weak self] info,index,commit in
            guard let self, self.locations.indices.contains(index),
                  case let .named(name) = self.locations[index] else { return [] }
            if let source = info.draggingSource as? NoteDrag {
                guard source.owner == self.host.scope, self.editor.scope == source.owner,
                      info.draggingSourceOperationMask.contains(.move) else { return [] }
                if commit { self.move(source.ids,to:name) }
                return .move
            }
            return self.acceptImages(info,into:.named(name),commit:commit)
        }
    }

    func acceptImages(_ info: NSDraggingInfo, into folder: Folder, commit: Bool) -> NSDragOperation {
        guard editor.scope == host.scope, folder != .trash, info.draggingSourceOperationMask.contains(.copy),
              ImageImport.canRead(info.draggingPasteboard) else { return [] }
        if !commit { return .copy }
        do {
            let ids = try ImageImport.importImages(from:info.draggingPasteboard,into:host.store)
            guard !ids.isEmpty else { return [] }
            var note = Note(folder:folder.editableName ?? "",pinned:folder == .pinned,
                            blocks:ids.map { Block(type:.image,attachmentId:$0) })
            note.blocks.append(Block())
            host.save(note)
            filter = folder
            search.stringValue = ""
            selectedIDs = []
            tasks = false
            creating = false
            editor.present(note)
            reload()
            openEditor()
            editor.body.focusBlock(note.blocks.last!.id)
            return .copy
        } catch { editor.body.importFailed?(error); return [] }
    }

    func refreshSearchIfNeeded() {
        guard !search.stringValue.isEmpty else { return }
        reload(selectFirst:entries.isEmpty && !creating && window?.firstResponder !== editor.body)
    }

    init(host: App) {
        self.host = host
        editor = NoteSheet(host:host,compact:false)
        super.init(frame:.zero)
        editor.goBack = { [weak self] in self?.back() }
        shade.closeDrawer = { [weak self] in self?.setDrawer(false) }
        [list,editor,shade,sidebar,divider].forEach { $0.clipsToBounds = true; addSubview($0) }
        [brand,closeDrawer,leftScroll,addFolder,widget,desktops,settings].forEach { sidebar.addSubview($0) }
        [middleScroll,searchBar,listTitle,count,empty,collapse,modes,options,create].forEach { list.addSubview($0) }
        modes.addSubview(memos)
        modes.addSubview(todos)
        searchBar.addSubview(search)
        for pill in [collapse,options,closeDrawer] { pill.tint = Ink.pill }
        for pill in [addFolder,settings,desktops,widget] { pill.alignment = .left }
        addFolder.contentTintColor = Ink.honey
        widget.contentTintColor = Ink.honey
        create.tint = Ink.check
        create.contentTintColor = .white
        search.isBordered = false
        search.drawsBackground = false
        search.font = .systemFont(ofSize:14)
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.focusRingType = .none
        empty.alignment = .center
        for (table,scroll) in [(items,middleScroll),(folders,leftScroll)] {
            table.headerView = nil
            table.addTableColumn(NSTableColumn(identifier:NSUserInterfaceItemIdentifier("row")))
            table.rowHeight = table === items ? 80 : 44
            table.style = .plain
            table.intercellSpacing = .zero
            table.delegate = self
            table.dataSource = self
            table.backgroundColor = .clear
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            table.focusRingType = .none
            table.target = self
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.automaticallyAdjustsContentInsets = false
            scroll.documentView = table
        }
        items.activate = { [weak self] row,clicks in self?.openRow(row,clicks:clicks) }
        folders.activate = { [weak self] row,_ in
            guard let self, self.drawer, self.locations.indices.contains(row), let folder = self.locations[row] else { return }
            self.select(folder)
        }
        folders.menuAt = { [weak self] row in
            guard let self, self.locations.indices.contains(row), let name = self.locations[row]?.editableName
            else { return nil }
            let menu = NSMenu()
            menu.addItem(Choice("重命名文件夹…") { [weak self] in self?.rename(name) })
            return menu
        }
        items.menuAt = { [weak self] row in
            guard let self, self.entries.indices.contains(row) else { return nil }
            if self.selectedIDs.count > 1 && self.items.isRowSelected(row) { return self.batchMenu() }
            return self.host.noteMenu(id:self.entries[row].note.id)
        }
        prepareDrops()
        updateDesktop()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        if wide { drawer = false }
        let side: CGFloat = wide ? min(246,max(198,floor(w*0.202))) : min(300,floor(w*0.786))
        let left: CGFloat = wide ? side : 0
        let mid: CGFloat = single ? w : min(358,max(270,floor((w-left)*0.355)))
        let offset: CGFloat = drawer && single ? side : left
        sidebar.isHidden = !wide && !drawer
        shade.isHidden = !drawer
        divider.isHidden = sidebar.isHidden
        brand.isHidden = drawer
        closeDrawer.isHidden = wide
        list.isHidden = single && detail
        editor.isHidden = single && !detail
        editor.showsBack = single
        sidebar.frame = NSRect(x:0,y:0,width:side,height:h)
        shade.frame = bounds
        divider.frame = NSRect(x:side-1,y:0,width:1,height:h)
        list.frame = NSRect(x:offset,y:0,width:mid,height:h)
        let editorX = single ? 0 : left+mid
        editor.frame = NSRect(x:editorX,y:0,width:w-editorX,height:h)
        brand.frame = NSRect(x:22,y:h-43,width:side-44,height:28)
        closeDrawer.frame = NSRect(x:16,y:h-47,width:38,height:38)
        leftScroll.frame = NSRect(x:11,y:156,width:side-22,height:max(0,h-216))
        addFolder.frame = NSRect(x:21,y:117,width:side-30,height:34)
        widget.frame = NSRect(x:21,y:81,width:side-30,height:34)
        desktops.frame = NSRect(x:21,y:46,width:side-30,height:34)
        settings.frame = NSRect(x:21,y:9,width:side-32,height:34)
        let inset: CGFloat = single ? 16 : 13
        let bar = mid-2*inset
        collapse.frame = NSRect(x:inset,y:h-47,width:38,height:38)
        options.frame = NSRect(x:mid-inset-38,y:h-47,width:38,height:38)
        let segment: CGFloat = single ? 140 : 132
        modes.frame = NSRect(x:floor((mid-segment)/2),y:h-47,width:segment,height:38)
        memos.frame = NSRect(x:3,y:3,width:segment/2-3,height:32)
        todos.frame = NSRect(x:segment/2,y:3,width:segment/2-3,height:32)
        listTitle.frame = NSRect(x:inset-1,y:h-93,width:bar,height:34)
        count.frame = NSRect(x:inset,y:h-114,width:bar,height:20)
        searchBar.frame = NSRect(x:inset,y:h-160,width:bar,height:36)
        search.frame = NSRect(x:8,y:6,width:bar-16,height:23)
        let bottom: CGFloat = single ? 78 : 72
        middleScroll.frame = NSRect(x:inset,y:bottom,width:bar,height:max(0,h-166-bottom))
        let plus: CGFloat = single ? 54 : 46
        create.frame = NSRect(x:floor((mid-plus)/2),y:13,width:plus,height:plus)
        moveSelection.frame = NSRect(x:floor(mid/2)-57,y:17,width:114,height:38)
        empty.frame = NSRect(x:inset,y:(h-115)/2,width:bar,height:23)
        folders.tableColumns.first?.width = leftScroll.contentSize.width
        items.tableColumns.first?.width = middleScroll.contentSize.width
        refreshHighlight()
    }

    func setDrawer(_ open: Bool) {
        drawer = open && !wide
        if !drawer { editingFolders = false }
        folders.reloadData()
        needsLayout = true
    }

    func updateDesktop() {
        widget.title = "  " + host.widgetActionTitle
        desktops.title = "  桌面便签  " + String(host.panels.count)
    }

    func makeFolder() {
        guard let name = host.promptFolder() else { return }
        select(.named(name))
    }

    private func rename(_ name: String) {
        guard let target = host.promptFolder(renaming:name) else { return }
        if filter == .named(name) { filter = .named(target) }
        if !editor.note.deleted, editor.note.folder == name {
            var draft = editor.note
            draft.folder = target
            editor.present(draft)
        }
        reload()
    }

    func select(_ folder: Folder) {
        filter = folder
        detail = false
        creating = false
        search.stringValue = ""
        selectedTask = nil
        setDrawer(false)
        reload(selectFirst:true)
    }

    func showTasks(_ value: Bool) {
        guard tasks != value else { return }
        tasks = value
        detail = false
        creating = false
        selectedTask = nil
        reload(selectFirst:true)
        needsLayout = true
    }

    func reload(selectFirst: Bool = false) {
        blocked = true
        defer { blocked = false }
        do {
            var names = try host.store.folders()
            if let name = filter.editableName, !names.contains(name) { names.append(name) }
            counts = try host.store.folderCounts()
            locations = [.all,.pinned,.trash,nil,.named("")] + names.map { .named($0) }
            folders.reloadData()
            folders.selectRowIndexes(IndexSet(integer:locations.firstIndex(of:filter) ?? 0),byExtendingSelection:false)
            entries = try host.store.listings(filter,search:search.stringValue,tasks:tasks)
            listTitle.stringValue = tasks && filter == .all ? "全部待办" : filter.name
            empty.stringValue = !search.stringValue.isEmpty ? "没有找到匹配项" :
                (filter == .trash ? "最近删除为空" : (tasks ? "点下方 ＋ 新建待办" : "点下方 ＋ 新建备忘"))
            empty.isHidden = !entries.isEmpty
            memos.tint = tasks ? .clear : Ink.track
            memos.contentTintColor = tasks ? Ink.muted : Ink.honey
            todos.tint = tasks ? Ink.track : .clear
            todos.contentTintColor = tasks ? Ink.honey : Ink.muted
            let help = tasks ? "新建待办" : "新建备忘录"
            create.toolTip = help
            create.setAccessibilityLabel(help)
            search.placeholderString = tasks ? "搜索待办" : "搜索"
            let group = !selectFirst && selectedIDs.count > 1 ? selectedIDs : []
            items.allowsMultipleSelection = !tasks && filter != .trash
            items.reloadData()
            var row = entries.firstIndex { $0.note.id == editor.note.id && $0.task?.id == selectedTask }
                ?? entries.firstIndex { $0.note.id == editor.note.id }
            if selectFirst {
                row = entries.isEmpty ? nil : 0
                if let first = entries.first { try present(first) }
                else { editor.present(blank()); selectedTask = nil; detail = false; needsLayout = true }
            }
            if !group.isEmpty {
                let indexes = IndexSet(entries.indices.filter { group.contains(entries[$0].note.id) })
                items.selectRowIndexes(indexes,byExtendingSelection:false)
            } else if let row {
                selectedTask = entries[row].task?.id
                items.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
                if selectFirst { items.scrollRowToVisible(row) }
            } else { items.deselectAll(nil) }
            updateSelection()
        } catch { host.fail(error) }
    }

    private func refreshHighlight() {
        let range = items.rows(in:items.visibleRect)
        guard range.location != NSNotFound else { return }
        for i in range.location..<NSMaxRange(range) {
            (items.view(atColumn:0,row:i,makeIfNecessary:false) as? NoteRow)?.selected = (!single || selectedIDs.count > 1) && items.isRowSelected(i)
        }
    }

    private func blank() -> Note {
        var note = Note(pinned:filter == .pinned)
        if case let .named(name) = filter { note.folder = name }
        if tasks { note.blocks = [Block(type:.check)] }
        return note
    }

    func new(checklist: Bool = false) {
        if filter == .trash { filter = .all }
        search.stringValue = ""
        selectedIDs = []
        tasks = checklist
        selectedTask = nil
        creating = true
        editor.present(blank())
        reload()
        openEditor()
    }

    private func openEditor() {
        detail = true
        setDrawer(false)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(editor.body)
    }

    func back() {
        if drawer { setDrawer(false); return }
        guard single && detail else { return }
        if editor.body.hasMarkedText() { editor.body.unmarkText() }
        window?.makeFirstResponder(nil)
        detail = false
        needsLayout = true
        reload()
        if items.selectedRow >= 0 { items.scrollRowToVisible(items.selectedRow) }
    }

    func reveal(_ note: Note) {
        filter = note.deleted ? .trash : .all
        search.stringValue = ""
        selectedIDs = []
        tasks = false
        selectedTask = nil
        creating = false
        editor.present(note)
        reload()
        if items.selectedRow >= 0 { items.scrollRowToVisible(items.selectedRow) }
        openEditor()
    }

    func saved(_ n: Note) {
        if window?.firstResponder === editor.body { detail = true }
        if n.hasContent { creating = false }
        if case .named = filter, filter != .named(n.folder), !n.deleted {
            filter = .named(n.folder)
            search.stringValue = ""
        }
        if filter == .pinned && !n.pinned { filter = .all }
    }

    func focusSearch() {
        detail = false
        setDrawer(false)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(search)
    }

    private func present(_ entry: Listing) throws {
        guard let note = try host.store.record(entry.note.id)?.note else { return }
        creating = false
        editor.present(note)
        selectedTask = entry.task?.id
        if let id = selectedTask { editor.body.focusBlock(id) }
        let query = search.stringValue
        if !query.isEmpty, let id = try host.store.matchingBlock(noteID:note.id,search:query) {
            editor.body.highlight(query,in:id)
        } else { editor.body.clearHighlight() }
    }

    func controlTextDidChange(_ obj: Notification) { reload(selectFirst:true) }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === items ? entries.count : locations.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRow() }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        tableView === items || locations[row] != nil
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if tableView === items {
            let id = NSUserInterfaceItemIdentifier(tasks ? "task" : "note")
            let cell = items.makeView(withIdentifier:id, owner:self) as? NoteRow ?? NoteRow(frame:.zero)
            let entry = entries[row]
            cell.identifier = id
            let query = search.stringValue
            let snippet = query.isEmpty || tasks ? nil : try? host.store.matchingSnippet(noteID:entry.note.id,search:query)
            cell.fill(entry,query:query,snippet:snippet,cover:cover(for:entry),selected:(!single || selectedIDs.count > 1) && items.isRowSelected(row),deleted:filter == .trash) { [weak self] in
                guard let self, let task = entry.task else { return }
                self.host.toggleTask(entry.note.id,block:task.id)
            }
            return cell
        }
        guard let folder = locations[row] else {
            return FolderHeading(editing:editingFolders,enabled:locations.count > 5) { [weak self] in
                guard let self else { return }
                self.editingFolders.toggle()
                self.folders.reloadData()
            }
        }
        let id = NSUserInterfaceItemIdentifier("folder")
        let cell = folders.makeView(withIdentifier:id,owner:self) as? FolderRow ?? FolderRow(frame:.zero)
        cell.identifier = id
        var renameAction: (() -> Void)?
        if editingFolders, let name = folder.editableName {
            renameAction = { [weak self] in self?.rename(name) }
        }
        cell.fill(folder,total:counts[folder] ?? 0,selected:folder == filter,rename:renameAction)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !blocked, let view = notification.object as? NSTableView else { return }
        if view === items {
            updateSelection()
            if view.numberOfSelectedRows > 1 { return }
        }
        guard view.selectedRow >= 0 else { return }
        if view === folders {
            if let folder = locations[view.selectedRow], folder != filter { select(folder) }
        } else if entries.indices.contains(view.selectedRow) {
            do { try present(entries[view.selectedRow]); refreshHighlight() }
            catch { host.fail(error) }
        }
    }

    private func openRow(_ row: Int, clicks: Int) {
        guard entries.indices.contains(row) else { return }
        do {
            try present(entries[row])
            if single { openEditor() }
            else if clicks == 2 { host.float(editor.note) }
            else { detail = true }
        } catch { host.fail(error) }
    }

    private func optionsMenu() -> NSMenu {
        let menu = selectedIDs.count > 1 ? batchMenu() : NSMenu()
        menu.addItem(Choice("新建备忘录") { [weak self] in self?.new() })
        menu.addItem(Choice("新建待办") { [weak self] in self?.new(checklist:true) })
        menu.addItem(Choice("新建文件夹…") { [weak self] in self?.makeFolder() })
        if let name = filter.editableName {
            menu.addItem(Choice("重命名文件夹…") { [weak self] in self?.rename(name) })
        }
        menu.addItem(.separator())
        menu.addItem(Choice(host.widgetActionTitle) { [weak self] in self?.host.toggleWidget() })
        let desktop = NSMenuItem(title:"桌面便签",action:nil,keyEquivalent:"")
        desktop.submenu = host.desktopMenu()
        menu.addItem(desktop)
        menu.addItem(Choice("打开速记窗口") { [weak self] in self?.host.quickNote() })
        menu.addItem(Choice("全局速记快捷键…") { [weak self] in self?.host.configureQuickNote() })
        menu.addItem(Choice("导出全部备忘为 Markdown…") { [weak self] in self?.host.exportNotes() })
        menu.addItem(Choice("账号与同步…") { [weak self] in self?.host.configure() })
        return menu
    }
}
