import AppKit

@MainActor
final class SettingsWindow: NSWindow {
    private unowned let host: App
    private let accountName = label("",14,Ink.text,weight:.medium)
    private let accountStatus = label("",12,Ink.muted)
    private let accountButton = NSButton()
    private let theme = NSSegmentedControl()
    private let stickyCount = label("",13,Ink.muted)
    private let widget = NSSwitch()
    private let startup = NSSwitch()
    private let shortcut = NSSwitch()
    private let modifiers = NSPopUpButton()
    private let letter = NSPopUpButton()

    init(host: App) {
        self.host = host
        super.init(contentRect:NSRect(x:0,y:0,width:516,height:500),
                   styleMask:[.titled,.closable],backing:.buffered,defer:false)
        title = "Jotfinch 设置"
        isReleasedWhenClosed = false
        backgroundColor = Ink.pane
        titlebarAppearsTransparent = true
        let view = makeContent()
        setContentSize(view.frame.size)
        contentView = view
        refresh()
        center()
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    func refreshStatus() {
        let user = host.profile?.user
        var status = host.settingsStatus
        if let user, !user.email.isEmpty, user.email != user.display {
            status += " · " + user.email
        }
        guard accountStatus.stringValue != status else { return }
        accountStatus.stringValue = status
        accountStatus.toolTip = status
    }

    func refresh() {
        let user = host.profile?.user
        accountName.stringValue = user?.display ?? "本机空间"
        accountName.toolTip = user?.display
        refreshStatus()
        accountButton.title = user == nil ? "统一登录…" : "管理账号…"
        if let index = ThemeMode.allCases.firstIndex(of: host.themeMode) {
            theme.selectedSegment = index
        }
        stickyCount.stringValue = "\(host.panels.count) 张"
        widget.state = host.desktopWidget.isVisible ? .on : .off
        startup.state = host.startsAtLogin ? .on : .off
        let current = host.quickShortcut
        shortcut.state = current.enabled ? .on : .off
        modifiers.selectItem(withTitle:current.combination)
        letter.selectItem(withTitle:current.key)
    }

    private func makeContent() -> NSView {
        let width: CGFloat = 516
        let inset: CGFloat = 20
        let groupWidth = width - 2*inset
        func button(_ text: String, _ action: Selector, control existing: NSButton? = nil) -> NSButton {
            let control = existing ?? NSButton()
            control.title = text
            control.bezelStyle = .rounded
            control.target = self
            control.action = action
            control.frame.size = NSSize(width:102,height:32)
            return control
        }
        func toggle(_ control: NSSwitch, _ name: String, _ action: Selector) -> NSSwitch {
            control.target = self
            control.action = action
            control.setAccessibilityLabel(name)
            control.frame.size = control.intrinsicContentSize
            return control
        }
        func row(_ symbol: String, _ name: NSTextField, _ detail: NSTextField? = nil,
                 controls: NSView...) -> NSView {
            let height: CGFloat = detail == nil ? 44 : 58
            let view = NSView(frame:NSRect(x:0,y:0,width:groupWidth,height:height))
            let mark = NSImageView(image:icon(symbol,size:16))
            mark.contentTintColor = Ink.honey
            mark.setAccessibilityElement(false)
            mark.frame = NSRect(x:14,y:height/2-11,width:22,height:22)
            view.addSubview(mark)
            var right = groupWidth-14
            for control in controls.reversed() {
                let size = control.frame.size
                control.frame.origin = NSPoint(x:right-size.width,y:floor((height-size.height)/2))
                right -= size.width+8
            }
            let available = right-46
            name.frame = NSRect(x:46,y:height/2-(detail == nil ? 10 : 1),width:available,height:20)
            view.addSubview(name)
            if let detail {
                detail.frame = NSRect(x:46,y:height/2-19,width:available,height:17)
                view.addSubview(detail)
            }
            for control in controls { view.addSubview(control) }
            return view
        }
        func group(_ title: String, _ rows: [NSView]) -> NSView {
            let height = rows.reduce(CGFloat.zero) { $0 + $1.frame.height }
            let section = NSView(frame:NSRect(x:0,y:0,width:groupWidth,height:height+26))
            let heading = label(title,13,Ink.text,weight:.semibold)
            heading.frame = NSRect(x:2,y:height+6,width:groupWidth-4,height:20)
            section.addSubview(heading)
            let card = RoundedPaper(Ink.card)
            card.radius = 12
            card.frame = NSRect(x:0,y:0,width:groupWidth,height:height)
            section.addSubview(card)
            var top = height
            for (index,item) in rows.enumerated() {
                if index > 0 {
                    let line = Paper(Ink.line)
                    line.frame = NSRect(x:46,y:top,width:groupWidth-60,height:1)
                    card.addSubview(line)
                }
                top -= item.frame.height
                item.frame.origin.y = top
                card.addSubview(item)
            }
            return section
        }

        let exportButton = button("导出…",#selector(exportAll))
        exportButton.toolTip = "导出全部备忘为 Markdown（⌘⇧E）"
        let account = group("账号与同步",[
            row("person.crop.circle",accountName,accountStatus,
                controls:button("",#selector(manageAccount),control:accountButton)),
            row("square.and.arrow.up",label("导出全部备忘",14),label("Markdown 文件和原图",12,Ink.muted),
                controls:exportButton)
        ])
        theme.segmentCount = ThemeMode.allCases.count
        theme.trackingMode = .selectOne
        theme.segmentStyle = .rounded
        for (index, mode) in ThemeMode.allCases.enumerated() {
            theme.setLabel(mode.title, forSegment: index)
            theme.setWidth(72, forSegment: index)
        }
        theme.target = self
        theme.action = #selector(changeTheme)
        theme.setAccessibilityLabel("主题外观")
        theme.sizeToFit()
        let appearance = group("外观",[
            row("circle.lefthalf.filled",label("主题外观",14),controls:theme)
        ])
        stickyCount.alignment = .right
        stickyCount.frame.size = NSSize(width:72,height:18)
        let manage = button("管理",#selector(manageStickies(_:)))
        manage.image = icon("chevron.down",size:10)
        manage.imagePosition = .imageRight
        manage.imageHugsTitle = true
        manage.setAccessibilityLabel("管理桌面便签")
        manage.toolTip = "编辑备忘时按 ⌘⇧D 贴到桌面或从桌面移除"
        widget.toolTip = "显示或隐藏桌面小组件（⌘⌥W）"
        let desktop = group("桌面与启动",[
            row("square.grid.2x2",label("显示桌面小组件",14),
                controls:toggle(widget,"显示桌面小组件",#selector(changeWidget))),
            row("rectangle.on.rectangle",label("桌面便签",14),controls:stickyCount,manage),
            row("power",label("登录 Mac 时启动 Jotfinch",14),
                controls:toggle(startup,"登录 Mac 时启动 Jotfinch",#selector(changeStartup)))
        ])

        // Choose a different combination even when the default key is already in use.
        modifiers.addItems(withTitles:QuickShortcut.combinations.map(\.0))
        modifiers.setAccessibilityLabel("速记快捷键修饰键")
        modifiers.frame.size = NSSize(width:96,height:30)
        letter.addItems(withTitles:QuickShortcut.keys.map(\.0))
        letter.setAccessibilityLabel("速记快捷键字母或数字")
        letter.frame.size = NSSize(width:60,height:30)
        for control in [modifiers,letter] {
            control.target = self
            control.action = #selector(changeShortcut)
        }
        let quick = group("速记",[
            row("square.and.pencil",label("速记窗口",14),label("自动保存到「默认」文件夹",12,Ink.muted),
                controls:button("打开速记",#selector(openQuickNote))),
            row("keyboard",label("全局快捷键",14),label("在其他应用中呼出速记窗口",12,Ink.muted),
                controls:modifiers,letter,toggle(shortcut,"启用全局速记快捷键",#selector(changeShortcut)))
        ])

        let groups = [account,appearance,desktop,quick]
        let gap: CGFloat = 16
        let content = Paper(Ink.pane)
        let height = groups.reduce(CGFloat.zero) { $0 + $1.frame.height } + gap*CGFloat(groups.count) + inset
        content.frame = NSRect(x:0,y:0,width:width,height:height)
        var top = height
        for section in groups {
            top -= gap+section.frame.height
            section.frame.origin = NSPoint(x:inset,y:top)
            content.addSubview(section)
        }
        return content
    }

    @objc private func manageAccount() { host.configure() }
    @objc private func exportAll() { host.exportAll() }
    @objc private func openQuickNote() { host.quickNote() }

    @objc private func changeTheme() {
        let index = theme.selectedSegment
        guard ThemeMode.allCases.indices.contains(index) else { return }
        host.setThemeMode(ThemeMode.allCases[index])
    }

    @objc private func manageStickies(_ sender: NSButton) {
        host.desktopMenu().popUp(positioning:nil,at:NSPoint(x:0,y:sender.bounds.maxY),in:sender)
    }

    @objc private func changeWidget() {
        host.toggleWidget()
        widget.state = host.desktopWidget.isVisible ? .on : .off
    }

    @objc private func changeStartup() {
        do { try host.setStartsAtLogin(startup.state == .on) }
        catch { host.fail(error) }
        startup.state = host.startsAtLogin ? .on : .off
    }

    @objc private func changeShortcut() {
        let value = QuickShortcut(enabled:shortcut.state == .on,key:letter.title,combination:modifiers.title)
        do { try host.setQuickShortcut(value) }
        catch { refresh(); host.fail(error) }
    }
}
