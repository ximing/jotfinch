import AppKit
import ServiceManagement

@MainActor
final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let themePreference = "Jotfinch.ThemeMode"
    private let root: URL
    private let imageIndex = ImageTextIndex()
    private let quickKey = QuickHotKey()
    private var quickPanel: QuickPanel?
    private var quickMenuItem: NSMenuItem?
    private var themeMenuItems = [ThemeMode: NSMenuItem]()
    private(set) var themeMode: ThemeMode = .system
    private(set) var settingsWindow: SettingsWindow?
    private var localStartup = false
    private var localShortcut = QuickShortcut()
    private var useSystemPreferences: Bool { main != nil && !isolated }
    private(set) var store: Store
    private(set) var sync: Sync
    private(set) var profile: Profile?
    private(set) var scope = UUID()
    private(set) lazy var desktopWidget = DesktopWidget(host:self)
    private var widgetMenuItem: NSMenuItem?
    var widgetActionTitle: String { desktopWidget.isVisible ? "隐藏桌面小组件" : "添加桌面小组件" }
    private var pendingWidget: WidgetBridge.Action?
    private var isolated: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["JF_DEMO_HOME"] != nil { return true }
        #endif
        return benchmarking
    }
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
    private var benchmarkWidget = false
    private var sheets: [NoteSheet] {
        var editors = [NoteSheet]()
        if let library { editors.append(library.editor) }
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
        main.minSize = NSSize(width:340,height:466)
        main.isReleasedWhenClosed = false
        quickKey.action = { [weak self] in self?.quickNote() }
        if useSystemPreferences {
            if let raw = UserDefaults.standard.string(forKey: Self.themePreference),
               let saved = ThemeMode(rawValue: raw) {
                themeMode = saved
            }
            NSApp.appearance = themeMode.appearance
            syncThemeMenu()
            do { try quickKey.restore(); updateQuickMenu() }
            catch { fail(error) }
        }
        if let saved = try? Profile.selected(in:root) {
            do {
                let active = try Store(at:saved.directory(inside:root))
                store = active
                sync = Sync(store:active)
                profile = saved
            } catch { fail(error) }
        }
        main.center()
        if !isolated { main.setFrameAutosaveName("Jotfinch.Library") }
        installLibrary()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(wake),
                                                           name:NSWorkspace.didWakeNotification,object:nil)
        if benchmarking {
            if benchmarkWidget { desktopWidget.show() }
            main.close()
            print(benchmarkWidget ? "Widget benchmark ready" : "Desktop benchmark ready")
            fflush(stdout)
            return
        }
        #if DEBUG
        if isolated && ProcessInfo.processInfo.environment["JF_PREVIEW"] != nil { return }
        #endif
        main.makeKeyAndOrderFront(nil)
        if library.editorVisible { main.makeFirstResponder(library.editor.body) }
        NSApp.activate()
        if let action = pendingWidget { pendingWidget = nil; runWidget(action) }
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
        if !benchmarking { desktopWidget.restore() }
        widgetVisibilityChanged()
        sync.statusChanged = { [weak self] value in self?.showStatus(value) }
        sync.changed = { [weak self] ids in self?.received(ids) }
        sync.photoChanged = { [weak self] id in
            guard let self else { return }
            self.library.refreshCovers()
            for sheet in self.sheets where sheet.note.imageIDs.contains(id) {
                sheet.body.load(sheet.note.blocks,reset:false)
            }
        }
        sync.start(profile:profile,loginToken:token)
        if !benchmarking {
            imageIndex.start(store:store) { [weak self] in self?.library.refreshSearchIfNeeded() }
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        panels.values.forEach { $0.restoreVisible() }
        desktopWidget.restoreVisible()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        main.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        sync.wake()
        settingsWindow?.refresh()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { panels.isEmpty && !desktopWidget.isVisible && !quickKey.isActive }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !isolated { for (key,panel) in panels { panel.saveFrame(usingName:framePrefix + key) } }
        if !failedSave.isEmpty {
            for n in failedSave.values { do { try store.save(n) } catch { fail(error); return .terminateCancel } }
        }
        imageIndex.stop()
        desktopWidget.detach()
        quickKey.stop()
        return .terminateNow
    }

    @objc private func wake() { sync.wake() }

    private func showStatus(_ message: String) {
        status = message
        library?.setStatus(message)
        settingsWindow?.refreshStatus()
        if !benchmarking { desktopWidget.refresh() }
        for sheet in sheets {
            sheet.setStatus(failedSave[sheet.note.id] == nil ? message : "本机保存失败 · 请立即复制正文")
        }
    }

    func save(_ n: Note, source: NoteSheet? = nil) {
        if let source, source.scope != scope { return }
        do {
            try store.save(n)
            if !benchmarking { desktopWidget.refresh() }
            failedSave.removeValue(forKey:n.id)
            for editor in sheets where editor !== source && editor.note.id == n.id {
                editor.present(n)
            }
            if n.deleted, panels[n.id] != nil { desktop(n) }
            let current = library.editor.note.id == n.id
            if current { library.saved(n) }
            if current && (n.deleted != (library.filter == .trash)) {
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
            desktopWidget.refresh()
            let active = library.editor.note
            let firstSync = !library.creating && !active.hasContent && active.rev == 0 && !library.editor.body.hasMarkedText()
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
            (panel.contentView as? NoteSheet)?.body.closePreview()
            if !isolated { panel.saveFrame(usingName:framePrefix + id) }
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
            if isolated || !p.setFrameUsingName(key), let screen = NSScreen.main?.visibleFrame {
                let distance = CGFloat((panels.count-1) % 6) * 34
                p.setFrameTopLeftPoint(NSPoint(x:screen.maxX - p.frame.width - 26 - distance,
                                              y:screen.maxY - 26 - distance))
            }
            if !isolated { p.setFrameAutosaveName(key) }
            p.restoreVisible()
            p.orderFrontRegardless()
        }
        if !restoring {
            do { try store.setMetadata(panels.keys.sorted().joined(separator:","),for:"desktop") }
            catch { fail(error) }
        }
        for sheet in sheets where sheet.note.id == id { sheet.updateToolbar() }
        settingsWindow?.refresh()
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

    // Let an active Settings window sit in front of the floating quick note
    // without changing the draft's own level or hiding the draft.
    private var settingsLevel: NSWindow.Level {
        guard let quickPanel, quickPanel.isVisible else { return .normal }
        return quickPanel.level
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? SettingsWindow, window.level != settingsLevel else { return }
        window.level = settingsLevel
        window.orderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        (notification.object as? SettingsWindow)?.level = .normal
    }

    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow {
            if let sheet = win.contentView as? NoteSheet {
                sheet.body.closePreview()
                if sheet.scope == scope { store.leaveNote(sheet.note.id) }
            }
            if win === quickPanel {
                quickPanel = nil
                settingsWindow?.level = .normal
            }
            if win === settingsWindow { settingsWindow = nil }
            detached = detached.filter { $0.value !== win }
        }
    }

    func moveNotes(_ ids: Set<String>, to name: String) throws {
        for sheet in sheets where ids.contains(sheet.note.id) && sheet.body.hasMarkedText() { sheet.body.unmarkText() }
        guard ids.isDisjoint(with:failedSave.keys) else { throw LoginError.unsaved }
        let changed = try store.moveNotes(ids,to:name)
        if !changed.isEmpty {
            received(changed)
            sync.saved(immediate:true)
        }
    }

    private func patchNote(_ id: String, change: (inout Note) -> Void) {
        do {
            for sheet in sheets where sheet.note.id == id && sheet.body.hasMarkedText() { sheet.body.unmarkText() }
            guard var note = try store.record(id)?.note, failedSave[id] == nil else { return }
            let before = note
            change(&note)
            guard note != before else { return }
            note.updatedAt = nowMillis()
            save(note)
            library.reload()
        } catch { fail(error) }
    }

    func toggleTask(_ id: String, block: String) {
        if library.editor.note.id == id,
           let index = library.editor.note.blocks.firstIndex(where:{ $0.id == block }) {
            library.editor.body.toggle(index)
            library.reload()
        } else {
            patchNote(id) { n in
                guard !n.deleted, let i = n.blocks.firstIndex(where:{ $0.id == block && $0.type == .check }) else { return }
                n.blocks[i].checked.toggle()
            }
        }
    }

    func desktopMenu() -> NSMenu {
        let menu = NSMenu()
        let current = scope
        if main?.isVisible == true, library.editorVisible {
            let n = library.editor.note
            if !n.deleted, n.hasContent {
                menu.addItem(Choice(panels[n.id] == nil ? "将当前备忘贴到桌面" : "从桌面移除当前备忘") { [weak self] in
                    guard let self, self.scope == current, self.library.editor.note.id == n.id else { return }
                    self.library.editor.toggleDesktop()
                })
            }
        }
        if panels.isEmpty {
            menu.addItem(NSMenuItem(title:"还没有桌面便签",action:nil,keyEquivalent:""))
        } else {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for id in panels.keys.sorted() {
                guard let sheet = panels[id]?.contentView as? NoteSheet else { continue }
                let note = NSMenuItem(title:String(sheet.note.title.prefix(24)),action:nil,keyEquivalent:"")
                let actions = NSMenu()
                actions.addItem(Choice("在主窗口打开") { [weak self,weak sheet] in
                    if let self, let sheet, sheet.scope == self.scope { self.reveal(sheet.note) }
                })
                actions.addItem(Choice("从桌面移除") { [weak self,weak sheet] in
                    if let self, let sheet, sheet.scope == self.scope { self.desktop(sheet.note) }
                })
                note.submenu = actions
                menu.addItem(note)
            }
        }
        menu.addItem(.separator())
        menu.addItem(Choice("新建桌面便签…") { [weak self] in
            if self?.scope == current { self?.newDesktopNote() }
        })
        return menu
    }

    private func newDesktopNote() {
        let alert = NSAlert()
        alert.messageText = "新建桌面便签"
        let field = NSTextField(frame:NSRect(x:0,y:0,width:250,height:26))
        field.placeholderString = "输入第一行内容"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle:"贴到桌面")
        alert.addButton(withTitle:"取消")
        let current = scope
        guard alert.runModal() == .alertFirstButtonReturn, current == scope else { return }
        let text = field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let note = Note(folder:library.filter.editableName ?? "",blocks:[Block(type:.title,runs:[Run(text:text)]),Block()])
        save(note)
        if failedSave[note.id] == nil { desktop(note); reveal(note) }
    }

    func noteMenu(id: String) -> NSMenu? {
        guard let note = try? store.record(id)?.note else { return nil }
        let menu = NSMenu()
        let current = scope
        menu.addItem(Choice("历史版本…") { [weak self] in
            guard let self, self.scope == current, let n = try? self.store.record(id)?.note else { return }
            self.openHistory(n)
        })
        menu.addItem(Choice("导出为 Markdown…") { [weak self] in
            guard let self, self.scope == current, let n = try? self.store.record(id)?.note else { return }
            self.exportNotes([n])
        })
        menu.addItem(.separator())
        menu.addItem(Choice("在新窗口打开") { [weak self] in
            guard let self, self.scope == current, let n = try? self.store.record(id)?.note else { return }
            self.float(n)
        })
        if !note.deleted {
            menu.addItem(Choice(note.pinned ? "取消置顶" : "置顶") { [weak self] in
                if let self, self.scope == current { self.patchNote(id) { $0.pinned.toggle() } }
            })
            menu.addItem(Choice(panels[id] == nil ? "贴到桌面" : "从桌面移除") { [weak self] in
                guard let self, self.scope == current, let n = try? self.store.record(id)?.note else { return }
                self.desktop(n)
            })
            let move = NSMenuItem(title:"移动到",action:nil,keyEquivalent:"")
            move.submenu = folderMenu(current:note.folder) { [weak self] name in
                guard let self, self.scope == current else { return }
                self.patchNote(id) { if !$0.deleted { $0.folder = name } }
            }
            menu.addItem(move)
        }
        menu.addItem(.separator())
        menu.addItem(Choice(note.deleted ? "恢复" : "移至最近删除") { [weak self] in
            if let self, self.scope == current { self.patchNote(id) { $0.deleted = !note.deleted } }
        })
        return menu
    }

    func folderMenu(for editor: NoteSheet) -> NSMenu {
        folderMenu(current:editor.note.folder) { [weak editor] name in
            guard let editor, !editor.note.deleted else { return }
            editor.update { $0.folder = name }
        }
    }

    private func folderMenu(current: String, move: @escaping (String) -> Void) -> NSMenu {
        let menu = NSMenu()
        for name in [""] + ((try? store.folders()) ?? []) {
            menu.addItem(Choice(Folder.named(name).name,on:current == name) {
                if current != name { move(name) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(Choice("新建文件夹…") { [weak self] in
            if let name = self?.promptFolder() { move(name) }
        })
        return menu
    }

    func promptFolder(renaming original: String? = nil) -> String? {
        let current = scope
        let alert = NSAlert()
        alert.messageText = original == nil ? "新建文件夹" : "重命名文件夹"
        let field = NSTextField(frame:NSRect(x:0,y:0,width:264,height:26))
        field.placeholderString = "文件夹名称"
        field.stringValue = original ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle:original == nil ? "新建" : "重命名")
        alert.addButton(withTitle:"取消")
        alert.window.initialFirstResponder = field
        while alert.runModal() == .alertFirstButtonReturn, current == scope {
            do {
                if let original {
                    if original == field.stringValue { return nil }
                    for sheet in sheets where sheet.body.hasMarkedText() { sheet.body.unmarkText() }
                    guard failedSave.isEmpty else { throw Failure.storage("请先处理未保存的本机更改") }
                    let result = try store.renameFolder(original,to:field.stringValue)
                    for sheet in sheets where result.changed.contains(sheet.note.id) {
                        if let note = try store.record(sheet.note.id)?.note { sheet.present(note) }
                    }
                    if !result.changed.isEmpty { sync.saved(immediate:true); desktopWidget.refresh() }
                    return result.name
                }
                return try store.createFolder(field.stringValue)
            } catch let error as FolderError {
                alert.informativeText = error.localizedDescription
            } catch { fail(error); return nil }
        }
        return nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "jotfinch" {
            if let action = WidgetBridge.action(for:url) {
                if library == nil { pendingWidget = action }
                else { runWidget(action) }
            } else { login?.accept(url) }
        }
    }

    private func runWidget(_ action: WidgetBridge.Action) {
        main.makeKeyAndOrderFront(nil)
        NSApp.activate()
        switch action {
        case .newNote: library.new()
        case .newChecklist: library.new(checklist:true)
        case .openList: library.showTasks(false); library.select(.all)
        }
    }

    private func switchProfile(_ next: Profile?, token: String? = nil) throws {
        let prior = profile
        let target = try Store(at:next?.directory(inside:root) ?? root)
        for editor in sheets where editor.body.hasMarkedText() { editor.body.unmarkText() }
        for n in failedSave.values { try store.save(n) }
        failedSave.removeAll()
        if let next, let token { try Credentials.update(next.credential,key:token) }
        try Profile.select(next,in:root)
        // Settings may have been reopened while the browser was authenticating.
        if let settingsWindow {
            main.makeKeyAndOrderFront(nil)
            settingsWindow.close()
        }
        refresh?.invalidate()
        for sheet in sheets { sheet.body.closePreview() }
        imageIndex.stop()
        let previous = sync.retire()
        desktopWidget.detach()
        scope = UUID()
        for (key,panel) in panels {
            if !isolated { panel.saveFrame(usingName:framePrefix + key) }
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
        if library.editorVisible { main.makeFirstResponder(library.editor.body) }
        NSApp.activate()
        if let action = pendingWidget { pendingWidget = nil; runWidget(action) }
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
        main.makeKeyAndOrderFront(nil)
        settingsWindow?.close()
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

    @objc func showSettings() {
        if let settingsWindow {
            settingsWindow.refresh()
        } else {
            settingsWindow = SettingsWindow(host:self)
            settingsWindow?.delegate = self
        }
        settingsWindow?.level = settingsLevel
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    var settingsStatus: String {
        guard failedSave.isEmpty else { return "本机保存失败" }
        if profile == nil, status == "仅存本机" || status == "已存本机" {
            return "这里的备忘不会随账号同步"
        }
        return status
    }

    var startsAtLogin: Bool {
        useSystemPreferences ? SMAppService.mainApp.status == .enabled : localStartup
    }

    func setStartsAtLogin(_ enabled: Bool) throws {
        guard useSystemPreferences else { localStartup = enabled; return }
        guard enabled != startsAtLogin else { return }
        let service = SMAppService.mainApp
        if enabled {
            if service.status != .requiresApproval { try service.register() }
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } else {
            try service.unregister()
        }
    }

    func configure() {
        let current = scope
        let alert = NSAlert()
        alert.messageText = profile?.user.display ?? "统一登录"
        if let profile {
            alert.informativeText = profile.user.email + "\n退出后回到独立的本机空间。待同步笔记只在重新登录同一账号后发送。"
        } else {
            alert.informativeText = "通过系统浏览器登录，自动同步你的个人备忘录。本机空间独立保留，原有内容不会自动上传。"
        }
        let fields = NSView(frame:NSRect(x:0,y:0,width:350,height:55))
        let address = NSTextField(frame:NSRect(x:0,y:0,width:350,height:25))
        address.setAccessibilityLabel("服务地址")
        address.stringValue = profile?.service.absoluteString ?? Service.defaultAddress
        let first = label("服务地址",12)
        first.frame = NSRect(x:0,y:30,width:320,height:18)
        fields.addSubview(first)
        fields.addSubview(address)
        alert.accessoryView = fields
        alert.addButton(withTitle:profile == nil ? "统一登录" : "切换账号")
        alert.addButton(withTitle:"取消")
        if profile != nil { alert.addButton(withTitle:"退出登录") }
        let result = alert.runModal()
        guard current == scope else { return }
        do {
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
        if NSApp.keyWindow === main, library.editorVisible { return library.editor }
        return nil
    }

    private func updateQuickMenu() {
        quickMenuItem?.title = quickShortcut.enabled ? "速记窗口   " + quickShortcut.name : "速记窗口"
    }

    var quickShortcut: QuickShortcut { useSystemPreferences ? quickKey.selection : localShortcut }

    func setQuickShortcut(_ shortcut: QuickShortcut) throws {
        if useSystemPreferences {
            try quickKey.save(shortcut)
        } else {
            guard !shortcut.enabled || shortcut.registration != nil else { throw ShortcutError.unavailable }
            localShortcut = shortcut
        }
        updateQuickMenu()
    }

    @objc func quickNote() {
        guard NSApp.modalWindow == nil, library != nil else { return }
        NSApp.activate()
        if let panel = quickPanel { panel.makeKeyAndOrderFront(nil); return }
        let note = Note()
        let panel = QuickPanel(contentRect:NSRect(x:0,y:0,width:500,height:326),
                               styleMask:[.closable,.titled,.resizable,.utilityWindow],backing:.buffered,defer:false)
        panel.title = "速记 · 自动保存"
        panel.minSize = NSSize(width:340,height:230)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
        let editor = NoteSheet(host:self,compact:false)
        panel.contentView = editor
        panel.delegate = self
        quickPanel = panel
        detached[note.id] = panel
        editor.present(note)
        editor.setStatus(status)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(editor.body)
    }

    @objc func toggleWidget() { desktopWidget.toggle() }
    func widgetVisibilityChanged() {
        widgetMenuItem?.title = widgetActionTitle
        settingsWindow?.refresh()
    }
    @objc func newChecklist() { main.makeKeyAndOrderFront(nil); library.new(checklist:true) }
    @objc func newNote() { main.makeKeyAndOrderFront(nil); library.new() }
    @objc func newFolder() { main.makeKeyAndOrderFront(nil); library.makeFolder() }
    @objc func back() { library.back() }
    @objc func history() {
        if let sheet = active { openHistory(sheet.note) }
        else if library.items.selectedRow >= 0 { openHistory(library.editor.note) }
    }
    @objc func exportAll() { exportNotes() }
    @objc func search() { main.makeKeyAndOrderFront(nil); library.focusSearch() }
    @objc func toggleDesktop() { active?.toggleDesktop() }
    @objc func boldSelection() { active?.body.mark() }
    @objc func checkList() { active?.format(.check) }
    @objc func undoNote() { active?.body.undoEdit() }
    @objc func redoNote() { active?.body.undoEdit(redo:true) }

    func setThemeMode(_ mode: ThemeMode) {
        themeMode = mode
        library?.updateTheme()
        if useSystemPreferences {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.themePreference)
        }
        NSApp.appearance = mode.appearance
        syncThemeMenu()
        settingsWindow?.refresh()
        refreshAppearance()
    }

    private func syncThemeMenu() {
        for (mode, item) in themeMenuItems {
            item.state = mode == themeMode ? .on : .off
        }
    }

    private func refreshAppearance() {
        var seen = Set<ObjectIdentifier>()
        var windows = [NSWindow]()
        func collect(_ window: NSWindow?) {
            guard let window, seen.insert(ObjectIdentifier(window)).inserted else { return }
            windows.append(window)
        }
        if let main { collect(main) }
        collect(settingsWindow)
        collect(quickPanel)
        for panel in panels.values { collect(panel) }
        for win in detached.values { collect(win) }
        func mark(_ view: NSView) {
            view.needsDisplay = true
            for child in view.subviews { mark(child) }
        }
        for window in windows {
            if let content = window.contentView { mark(content) }
            window.invalidateShadow()
            window.displayIfNeeded()
        }
        desktopWidget.refreshAppearance()
    }

    func buildMenu() {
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
        app.addItem(.separator())
        own(app,"设置…",#selector(showSettings),",")
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏 Jotfinch",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出 Jotfinch",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = group("文件")
        own(file,"速记窗口",#selector(quickNote),"")
        quickMenuItem = file.items.last
        own(file,"新建备忘录",#selector(newNote),"n")
        own(file,"新建待办",#selector(newChecklist),"n",modifiers:[.command,.option])
        own(file,"新建文件夹…",#selector(newFolder),"n",modifiers:[.command,.shift])
        own(file,"历史版本…",#selector(history),"h",modifiers:[.command,.shift])
        own(file,"导出全部备忘为 Markdown…",#selector(exportAll),"e",modifiers:[.command,.shift])
        own(file,"返回列表",#selector(back),"[")
        own(file,"添加桌面小组件",#selector(toggleWidget),"w",modifiers:[.command,.option])
        widgetMenuItem = file.items.last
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
        let view = group("显示")
        let appearanceItem = NSMenuItem(title:"外观",action:nil,keyEquivalent:"")
        let appearanceMenu = NSMenu(title:"外观")
        themeMenuItems.removeAll()
        for mode in ThemeMode.allCases {
            let item = Choice(mode.title,on:mode == themeMode) { [weak self] in
                self?.setThemeMode(mode)
            }
            appearanceMenu.addItem(item)
            themeMenuItems[mode] = item
        }
        appearanceItem.submenu = appearanceMenu
        view.addItem(appearanceItem)
        let windows = group("窗口")
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }
}

#if DEBUG
extension App {
    func preparePreview() throws {
        NSApp.appearance = NSAppearance(named:.aqua)
        if try store.summaries().isEmpty {
            for (i,data) in [
                ("周末去景德镇","旅行","周五下班出发，在陶溪川附近住两晚。"),
                ("读书笔记 · 冬日漫步","阅读","走得慢一点，才看得清窗里的灯。"),
                ("家里的采购清单","生活","牛奶、乌龙茶和小番茄"),
                ("十二月的小结","工作","整理今年的设计稿，约定下次复盘时间。"),
                ("早晨的几件小事","生活","醒来先把窗户打开，煮一壶水。"),
                ("备忘录里的灵感","","记录随手想到的小点子。"),
                ("周六的书单","阅读","先看完书桌左边那本。"),
                ("窗台的植物","","绿萝和文竹"),
                ("散步时拍照的地方","旅行","晴天的午后")
            ].enumerated() {
                var n = Note(updatedAt:nowMillis() - Int64(i*21_600_000),folder:data.1,pinned:i<2,
                             blocks:[Block(type:.title,runs:[Run(text:data.0)]),Block(runs:[Run(text:data.2)])])
                if i == 0 {
                    n.blocks += [
                        Block(type:.heading,runs:[Run(text:"散步路线")]),
                        Block(runs:[Run(text:"上午去御窑博物馆，沿着老城的小巷慢慢走。下午留给集市，选一只日常用的茶杯。")]),
                        Block(type:.heading,runs:[Run(text:"出发前")]),
                        Block(type:.check,checked:true,runs:[Run(text:"订好返程车票")]),
                        Block(type:.check,runs:[Run(text:"相机电池充电")]),
                        Block(type:.check,runs:[Run(text:"带上轻便雨衣")])
                    ]
                }
                if i == 2 {
                    n.blocks[1].type = .check
                    n.blocks.append(Block(type:.check,runs:[Run(text:"厨房纸")]))
                }
                try store.save(n)
            }
        }
    }

    func capture(_ prefix: String) {
        guard isolated else { return }
        let note = library.editor.note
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
        func resize(_ width: CGFloat) {
            main.setContentSize(NSSize(width:width,height:722))
            main.contentView?.needsLayout = true
            main.contentView?.layoutSubtreeIfNeeded()
        }
        main.makeFirstResponder(nil)
        resize(1000)
        save(main.contentView,"-standard")
        resize(1170)
        save(main.contentView,"-wide")
        setThemeMode(.dark)
        save(main.contentView,"-wide-dark")
        setThemeMode(.light)
        library.showTasks(true)
        save(main.contentView,"-wide-tasks")
        library.showTasks(false)
        let libraryOnly = ProcessInfo.processInfo.environment["JF_LIBRARY_ONLY"] == "1"
        if !libraryOnly {
            library.items.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
            save(main.contentView,"-multi")
            library.reveal(note)
            if panels[note.id] == nil { desktop(note) }
            panels[note.id]?.setContentSize(NSSize(width: 335, height: 362))
            showSettings()
            save(settingsWindow?.contentView,"-settings")
            setThemeMode(.dark)
            save(settingsWindow?.contentView,"-settings-dark")
            settingsWindow?.close()
            setThemeMode(.light)
        }
        resize(770)
        save(main.contentView,"-medium")
        resize(386)
        save(main.contentView,"-narrow")
        library.setDrawer(true)
        save(main.contentView,"-drawer")
        library.setDrawer(false)
        library.showTasks(true)
        save(main.contentView,"-tasks")
        library.showTasks(false)
        library.items.scrollRowToVisible(library.items.numberOfRows-1)
        save(main.contentView,"-bottom")
        library.reveal(note)
        resize(340)
        save(main.contentView,"-editor")
        if libraryOnly { return }
        desktopWidget.show()
        main.close()
        save(desktopWidget.panel?.contentView,"-widget")
        desktopWidget.setTasks(true)
        save(desktopWidget.panel?.contentView,"-widget-tasks")
        desktopWidget.setCompact(true)
        save(desktopWidget.panel?.contentView,"-widget-small")
        if let sticky = panels[note.id]?.contentView as? NoteSheet {
            sticky.body.toggle(6)
            save(sticky,"-desktop")
        }
    }
}
#endif

extension App {
    func prepareBenchmark(widget: Bool = false) throws {
        benchmarking = true
        benchmarkWidget = widget
        let sample = String(repeating:"几行笔记。 Morning walk, 07:30. ",count:56)
        for i in 1...999 {
            let n = Note(blocks:[Block(type:.title,runs:[Run(text:"样例备忘录 #"+String(i))]),Block(runs:[Run(text:sample)])])
            try store.save(n)
        }
        let card = Note(pinned:true,blocks:[Block(type:.title,runs:[Run(text:"清单")])] +
                        (1...20).map { Block(type:.check,runs:[Run(text:"事项 " + String($0))]) })
        try store.save(card)
        if !widget { try store.setMetadata(card.id,for:"desktop") }
    }
}
