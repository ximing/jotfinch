import AppKit

@MainActor
private final class HistoryPreview: NSView {
    private let snapshots: [HistorySnapshot]
    private let selector = NSPopUpButton()
    private let text = NSTextView()
    var selection: HistorySnapshot { snapshots[selector.indexOfSelectedItem] }

    init(_ snapshots: [HistorySnapshot]) {
        self.snapshots = snapshots
        super.init(frame: NSRect(x: 0, y: 0, width: 444, height: 294))
        selector.frame = NSRect(x: 0, y: 262, width: 444, height: 30)
        selector.setAccessibilityLabel("历史版本")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        for (index, entry) in snapshots.enumerated() {
            let date = Date(timeIntervalSince1970: Double(entry.createdAt) / 1000)
            let title = entry.note.deleted ? "已删除" : String(entry.note.title.prefix(14))
            selector.addItem(withTitle: "\(snapshots.count - index)  ·  \(formatter.string(from: date))  ·  \(title)")
        }
        selector.target = self
        selector.action = #selector(updatePreview)
        addSubview(selector)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 444, height: 254))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        text.frame = NSRect(origin: .zero, size: scroll.contentSize)
        text.autoresizingMask = .width
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.isEditable = false
        text.textContainerInset = NSSize(width: 12, height: 12)
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityLabel("版本内容")
        scroll.documentView = text
        addSubview(scroll)
        updatePreview()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func updatePreview() {
        let preview = NSMutableAttributedString()
        for block in selection.note.blocks {
            let prefix: String
            switch block.type {
            case .check: prefix = block.checked ? "☑ " : "☐ "
            case .bullet: prefix = "• "
            case .ordered: prefix = "‣ "
            case .image: prefix = "〔图片〕"
            default: prefix = ""
            }
            let heading = block.type == .title || block.type == .heading
            let size: CGFloat = block.type == .title ? 21 : block.type == .heading ? 17 : 14
            preview.append(NSAttributedString(string: prefix, attributes: [.font:NSFont.systemFont(ofSize:size)]))
            for run in block.runs {
                let font = NSFont.systemFont(ofSize: size + (run.size == .s ? -2 : run.size == .l ? 3 : 0),
                                             weight: (heading || run.bold) ? .bold : .regular)
                preview.append(NSAttributedString(string: run.text, attributes: [.font:font]))
            }
            preview.append(NSAttributedString(string:"\n"))
        }
        preview.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location:0,length:preview.length))
        text.textStorage?.setAttributedString(preview)
        text.scrollToBeginningOfDocument(nil)
    }
}

extension App {
    func openHistory(_ note: Note) {
        let owner = scope
        do {
            let versions = try store.history(note.id)
            let alert = NSAlert()
            alert.messageText = "历史版本"
            if versions.isEmpty {
                alert.informativeText = "这条备忘还没有历史版本。修改后，本机会保留最近 20 个版本。"
                alert.addButton(withTitle: "知道了")
                alert.runModal()
                return
            }
            let preview = HistoryPreview(versions)
            alert.accessoryView = preview
            alert.informativeText = "本机保留最近 20 个版本。恢复前会保存当前内容，恢复后将同步到其他设备。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: note.deleted ? "移出最近删除并恢复" : "恢复此版本")
            guard alert.runModal() == .alertSecondButtonReturn, scope == owner else { return }
            let restored = try store.restoreHistory(noteID: note.id, snapshotID: preview.selection.id)
            save(restored)
            reveal(restored)
        } catch { fail(error) }
    }
}
