import AppKit
import ServiceManagement

@MainActor
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let root: URL
    private(set) var store: Store
    private(set) var sync: Sync
    private(set) var profile: Profile?
    private(set) var scope = UUID()
    private var login: LoginController?
    private var framePrefix: String {
        profile.map { "Jotfinch.Desktop." + $0.space + "." } ?? "Jotfinch.Desktop."
    }
    private(set) var panels = [String: Sticky]()
    private var detached = [String: NSWindow]()
    private var main: NSWindow!
    private var library: Library!
    private var status = "已存本机"
    private var refresh: Timer?
    private var failedSave = [String: Note]()
    private var restoring = false
    private var benchmarking = false
    private var sheets: [NoteSheet] {
        var editors = [library.editor]
        for panel in panels.values {
            if let e = panel.contentView as? NoteSheet { editors.append(e) }
        }
        for window in detached.values {
            if let e = window.contentView as? NoteSheet { editors.append(e) }
        }
        return editors
    }

    init(store: Store) {
        self.root = store.folder
        self.store = store
        sync = Sync(store:store)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        main = NSWindow(contentRect:NSRect(x:0,y:0,width:1070,height:690),
                        styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        main.title = "Jotfinch"
        main.titlebarAppearsTransparent = true
        main.toolbarStyle = .unifiedCompact
        main.titleVisibility = .hidden
        main.backgroundColor = Ink.pane
        main.minSize = NSSize(width:875,height:480)
        main.isReleasedWhenClosed = false
        if let saved = try? Profile.selected(in:root) {
            do {
                let active = try Store(at:saved.directory(inside:root))
                store = active
                sync = Sync(store:active)
                profile = saved
            } catch { fail(error) }
        }
        main.center()
        main.setFrameAutosaveName("Jotfinch.Library")
        installLibrary()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(wake),
                                                           name:NSWorkspace.didWakeNotification,object:nil)
        if benchmarking {
            main.close()
            print("Desktop benchmark ready")
            fflush(stdout)
            return
        }
        main.makeKeyAndOrderFront(nil)
        main.makeFirstResponder(library.editor.body)
        NSApp.activate()
    }

    private func installLibrary(token: String? = nil) {
        library = Library(host:self)
        main.contentView = library
        library.reload(selectFirst:true)
        restoring = true
        if let cards = try? store.metadata("desktop") {
            for id in cards.split(separator:",").map(String.init) {
                if let note = try? store.record(id)?.note, !note.deleted { desktop(note) }
            }
        }
        restoring = false
        sync.statusChanged = { [weak self] value in self?.showStatus(value) }
        sync.changed = { [weak self] ids in self?.received(ids) }
        sync.photoChanged = { [weak self] id in
            guard let self else { return }
            for sheet in self.sheets where sheet.note.imageIDs.contains(id) {
                sheet.body.load(sheet.note.blocks,reset:false)
            }
        }
        sync.start(profile:profile,loginToken:token)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        panels.values.forEach { $0.restoreVisible() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        main.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) { sync.wake() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { panels.isEmpty }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for (key,panel) in panels { panel.saveFrame(usingName:framePrefix + key) }
        if !failedSave.isEmpty {
            for n in failedSave.values { do { try store.save(n) } catch { fail(error); return .terminateCancel } }
        }
        return .terminateNow
    }

    @objc private func wake() { sync.wake() }

    private func showStatus(_ message: String) {
        status = message
        for sheet in sheets {
            sheet.setStatus(failedSave[sheet.note.id] == nil ? message : "本机保存失败 · 请立即复制正文")
        }
    }

    func save(_ n: Note, source: NoteSheet) {
        guard source.scope == scope else { return }
        do {
            try store.save(n)
            failedSave.removeValue(forKey:n.id)
            for editor in sheets where editor !== source && editor.note.id == n.id {
                editor.present(n)
            }
            if n.deleted, panels[n.id] != nil { desktop(n) }
            if source === library.editor && (n.deleted != (library.filter == .trash)) {
                library.reload(selectFirst:true)
            } else {
                refresh?.invalidate()
                refresh = Timer.scheduledTimer(withTimeInterval:0.18,repeats:false) { [weak self] _ in
                    Task { @MainActor in self?.library.reload() }
                }
            }
            sync.saved(immediate:n.deleted)
        } catch {
            let first = failedSave[n.id] == nil
            failedSave[n.id] = n
            showStatus(status)
            if first { fail(error) }
        }
    }

    private func received(_ ids: Set<String>) {
        do {
            for id in ids {
                guard failedSave[id] == nil, let n = try store.record(id)?.note else { continue }
                for editor in sheets where editor.note.id == id { editor.present(n) }
                if n.deleted && panels[id] != nil { desktop(n) }
            }
            let active = library.editor.note
            let firstSync = !active.hasContent && active.rev == 0 && !library.editor.body.hasMarkedText()
            library.reload(selectFirst:firstSync || active.deleted != (library.filter == .trash))
        } catch { fail(error) }
    }

    func fail(_ error: Error) {
        let alert = NSAlert(error:error)
        alert.runModal()
    }

    func reveal(_ note: Note) {
        main.makeKeyAndOrderFront(nil)
        library.reveal(note)
    }

    func desktop(_ note: Note) {
        let id = note.id
        if let panel = panels.removeValue(forKey:id) {
            panel.saveFrame(usingName:framePrefix + id)
            panel.close()
        } else if note.hasContent && !note.deleted {
            let p = Sticky(contentRect:NSRect(x:0,y:0,width:335,height:310),
                           styleMask:[.nonactivatingPanel,.borderless,.resizable],backing:.buffered,defer:false)
            p.title = note.title
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.isReleasedWhenClosed = false
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = false
            p.isFloatingPanel = false
            p.minSize = NSSize(width:268,height:175)
            p.level = NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopIconWindow))+1)
            p.collectionBehavior = [.canJoinAllSpaces,.stationary,.ignoresCycle,.fullScreenNone]
            let editor = NoteSheet(host:self,compact:true)
            editor.wantsLayer = true
            editor.layer?.cornerRadius = 17
            editor.layer?.masksToBounds = true
            p.contentView = editor
            panels[id] = p
            editor.present(note)
            editor.setStatus(status)
            let key = framePrefix + id
            if !p.setFrameUsingName(key), let screen = NSScreen.main?.visibleFrame {
                let distance = CGFloat((panels.count-1) % 6) * 34
                p.setFrameTopLeftPoint(NSPoint(x:screen.maxX - p.frame.width - 26 - distance,
                                              y:screen.maxY - 26 - distance))
            }
            p.setFrameAutosaveName(key)
            p.restoreVisible()
            p.orderFrontRegardless()
        }
        if !restoring {
            do { try store.setMetadata(panels.keys.sorted().joined(separator:","),for:"desktop") }
            catch { fail(error) }
        }
        for sheet in sheets where sheet.note.id == id { sheet.updateToolbar() }
    }

    func float(_ note: Note) {
        if let existing = detached[note.id] { existing.makeKeyAndOrderFront(nil); return }
        let win = NSWindow(contentRect:NSRect(x:0,y:0,width:580,height:540),
                           styleMask:[.closable,.resizable,.titled,.miniaturizable],backing:.buffered,defer:false)
        win.minSize = NSSize(width:360,height:260)
        win.isReleasedWhenClosed = false
        win.title = note.title
        let editor = NoteSheet(host:self,compact:false)
        win.contentView = editor
        win.delegate = self
        detached[note.id] = win
        editor.present(note)
        editor.setStatus(status)
        win.center()
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(editor.body)
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow {
            detached = detached.filter { $0.value !== win }
        }
    }

    func folderMenu(for editor: NoteSheet) -> NSMenu {
        let menu = NSMenu()
        for name in [""] + ((try? store.folders()) ?? []) {
            menu.addItem(Choice(name.isEmpty ? "未分类":name,on:editor.note.folder == name) { [weak editor] in
                editor?.update { $0.folder = name }
            })
        }
        menu.addItem(.separator())
        menu.addItem(Choice("新建文件夹…") { [weak editor] in
            let alert = NSAlert()
            alert.messageText = "移动到新文件夹"
            let field = NSTextField(frame:NSRect(x:0,y:0,width:240,height:24))
            field.placeholderString = "文件夹名称"
            alert.accessoryView = field
            alert.addButton(withTitle:"移动")
            alert.addButton(withTitle:"取消")
            alert.window.initialFirstResponder = field
            if alert.runModal() == .alertFirstButtonReturn {
                let name = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
                if !name.isEmpty { editor?.update { $0.folder = String(name.prefix(80)) } }
            }
        })
        return menu
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first(where: { $0.scheme == "jotfinch" }) { login?.accept(url) }
    }

    private func switchProfile(_ next: Profile?, token: String? = nil) throws {
        let prior = profile
        let target = try Store(at:next?.directory(inside:root) ?? root)
        for editor in sheets where editor.body.hasMarkedText() { editor.body.unmarkText() }
        for n in failedSave.values { try store.save(n) }
        failedSave.removeAll()
        if let next, let token { try Credentials.update(next.credential,key:token) }
        try Profile.select(next,in:root)
        refresh?.invalidate()
        let previous = sync.retire()
        scope = UUID()
        for (key,panel) in panels {
            panel.saveFrame(usingName:framePrefix + key)
            panel.setFrameAutosaveName("")
            panel.close()
        }
        panels.removeAll()
        for win in Array(detached.values) { win.close() }
        detached.removeAll()
        main.makeFirstResponder(nil)
        main.contentView = nil
        store = target
        sync = Sync(store:target)
        profile = next
        status = "已存本机"
        installLibrary(token:token)
        main.makeKeyAndOrderFront(nil)
        main.makeFirstResponder(library.editor.body)
        NSApp.activate()
        if let prior, prior.credential != next?.credential {
            do { try Credentials.update(prior.credential,key:nil) }
            catch { fail(error) }
        }
        if let previous, token != previous.key {
            let visibleScope = scope
            Task {
                do { try await previous.logout() }
                catch Failure.badKey { /* Already revoked. */ }
                catch {
                    if scope == visibleScope && profile == nil {
                        showStatus("已在本机退出 · 未能撤销远端会话")
                    }
                }
            }
        }
    }

    private func signIn(_ address: String, switching: Bool) {
        login?.stop()
        login = LoginController(window:main) { [weak self] result in
            guard let self else { return }
            self.login = nil
            switch result {
            case let .success((next,token)):
                do { try self.switchProfile(next,token:token) }
                catch { self.fail(error) }
            case .failure(.cancelled): self.showStatus("已取消登录")
            case .failure(let reason): self.fail(reason)
            }
        }
        do {
            showStatus("请在浏览器中完成登录")
            try login?.start(address:address,switching:switching)
        } catch { login = nil; fail(error) }
    }

    @objc func configure() {
        let alert = NSAlert()
        alert.messageText = profile?.user.display ?? "统一登录"
        if let profile {
            alert.informativeText = profile.user.email + "\n退出后回到独立的本机空间。待同步笔记只在重新登录同一账号后发送。"
        } else {
            alert.informativeText = "通过系统浏览器登录，自动同步你的个人备忘录。本机空间独立保留，原有内容不会自动上传。"
        }
        let fields = NSView(frame:NSRect(x:0,y:0,width:350,height:95))
        let address = NSTextField(frame:NSRect(x:0,y:36,width:350,height:25))
        address.stringValue = profile?.service.absoluteString ?? Service.defaultAddress
        let first = label("服务地址",12)
        first.frame = NSRect(x:0,y:66,width:320,height:18)
        let autostart = NSButton(checkboxWithTitle:"登录时启动 Jotfinch",target:nil,action:nil)
        autostart.frame = NSRect(x:0,y:0,width:326,height:26)
        let enabled = SMAppService.mainApp.status == .enabled
        autostart.state = enabled ? .on : .off
        [first,address,autostart].forEach { fields.addSubview($0) }
        alert.accessoryView = fields
        alert.addButton(withTitle:profile == nil ? "统一登录" : "切换账号")
        alert.addButton(withTitle:"完成")
        if profile != nil { alert.addButton(withTitle:"退出登录") }
        let result = alert.runModal()
        do {
            if enabled != (autostart.state == .on) {
                if enabled { try SMAppService.mainApp.unregister() }
                else { try SMAppService.mainApp.register() }
            }
            if result == .alertThirdButtonReturn {
                login?.stop()
                login = nil
                try switchProfile(nil)
            } else if result == .alertFirstButtonReturn {
                signIn(address.stringValue,switching:profile != nil)
            }
        } catch { fail(error) }
    }

    private var active: NoteSheet? {
        if let sheet = NSApp.keyWindow?.contentView as? NoteSheet { return sheet }
        if NSApp.keyWindow === main { return library.editor }
        return nil
    }

    @objc func newNote() { main.makeKeyAndOrderFront(nil); library.new() }
    @objc func search() { main.makeKeyAndOrderFront(nil); library.focusSearch() }
    @objc func toggleDesktop() { active?.toggleDesktop() }
    @objc func boldSelection() { active?.body.mark() }
    @objc func checkList() { active?.format(.check) }
    @objc func undoNote() { active?.body.undoEdit() }
    @objc func redoNote() { active?.body.undoEdit(redo:true) }

    private func buildMenu() {
        let menu = NSMenu()
        func group(_ name: String) -> NSMenu {
            let holder = NSMenuItem()
            menu.addItem(holder)
            let sub = NSMenu(title:name)
            holder.submenu = sub
            return sub
        }
        func own(_ parent: NSMenu, _ title: String, _ action: Selector, _ key: String,
                 modifiers: NSEvent.ModifierFlags = .command) {
            let item = parent.addItem(withTitle:title, action:action, keyEquivalent:key)
            item.target = self
            item.keyEquivalentModifierMask = modifiers
        }
        let app = group("Jotfinch")
        app.addItem(withTitle:"关于 Jotfinch",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        own(app,"账号与同步…",#selector(configure),",")
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏 Jotfinch",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出 Jotfinch",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = group("文件")
        own(file,"新建备忘录",#selector(newNote),"n")
        own(file,"切换桌面便签",#selector(toggleDesktop),"d",modifiers:[.command,.shift])
        file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = group("编辑")
        own(edit,"撤销",#selector(undoNote),"z")
        own(edit,"重做",#selector(redoNote),"z",modifiers:[.command,.shift])
        edit.addItem(.separator())
        edit.addItem(withTitle:"剪切",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
        edit.addItem(withTitle:"复制",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        edit.addItem(withTitle:"粘贴",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
        edit.addItem(withTitle:"全选",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
        edit.addItem(.separator())
        own(edit,"搜索备忘录",#selector(search),"f")
        let format = group("格式")
        own(format,"加粗",#selector(boldSelection),"b")
        own(format,"核对清单",#selector(checkList),"l",modifiers:[.command,.shift])
        let windows = group("窗口")
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }
}

#if DEBUG
extension App {
    func preparePreview() throws {
        if try store.summaries().isEmpty {
            for (i,data) in [
                ("周末购物清单","生活","鸡蛋"),("下周的三件事","工作","开一次短会，确认上线时间"),
                ("旅行带什么","生活","相机、备用电池、充电线"),("书摘","灵感","让每件东西都有自己的地方。"),
                ("给窗台的花换盆","生活","去花市看看素色的陶盆")
            ].enumerated() {
                var n = Note(updatedAt:nowMillis() - Int64(i*3_600_000),folder:data.1,pinned:i==0,
                             blocks:[Block(type:.title,runs:[Run(text:data.0)]),Block(runs:[Run(text:data.2)])])
                if i == 0 {
                    n.blocks[1].type = .check
                    n.blocks[1].checked = true
                    n.blocks.append(Block(type:.check,runs:[Run(text:"牛奶",bold:true)]))
                    n.blocks.append(Block(type:.check,runs:[Run(text:"咖啡豆")]))
                    n.blocks.append(Block(type:.check,runs:[Run(text:"全麦面包")]))
                }
                try store.save(n)
            }
        }
    }

    func capture(_ prefix: String) {
        let note = library.editor.note
        if panels[note.id] == nil { desktop(note) }
        func save(_ view: NSView?, _ name: String) {
            guard let view else { return }
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { return }
            view.cacheDisplay(in:view.bounds,to:bitmap)
            if let data = bitmap.representation(using:.png,properties:[:]) {
                try? data.write(to:URL(fileURLWithPath:prefix + name + ".png"))
            }
        }
        save(main.contentView,"-main")
        main.close()
        if let sticky = panels[note.id]?.contentView as? NoteSheet {
            sticky.body.toggle(2)
            save(sticky,"-desktop")
            panels[note.id]?.saveFrame(usingName:framePrefix + note.id)
        }
    }
}
#endif

extension App {
    func prepareBenchmark() throws {
        benchmarking = true
        let sample = String(repeating:"几行笔记。 Morning walk, 07:30. ",count:56)
        for i in 1...999 {
            let n = Note(blocks:[Block(type:.title,runs:[Run(text:"样例备忘录 #"+String(i))]),Block(runs:[Run(text:sample)])])
            try store.save(n)
        }
        let card = Note(pinned:true,blocks:[Block(type:.title,runs:[Run(text:"清单")])] +
                        (1...20).map { Block(type:.check,runs:[Run(text:"事项 " + String($0))]) })
        try store.save(card)
        try store.setMetadata(card.id,for:"desktop")
    }
}
