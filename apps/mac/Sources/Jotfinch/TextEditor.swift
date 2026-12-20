import AppKit
import ImageIO

private extension NSAttributedString.Key {
    static let bold = Self("JotBold")
    static let size = Self("JotSize")
}

struct Draft {
    var blocks: [Block]
    var range: NSRange
}

/// One UTF-16 range per paragraph. Decorations live in the gutter and do not
/// enter plain text, the clipboard or the shared cross-platform document.
final class BodyView: NSTextView {
    var blocks = [Block(type: .title)]
    var onChange: (([Block]) -> Void)?
    var loadImage: ((String) -> URL?)?
    var onCommit: (() -> Void)?
    var compact = false
    private var undoSteps = [Draft]()
    private var redoSteps = [Draft]()
    private var rendering = false
    private var lastEdit = Date.distantPast
    private var markedDuringEdit = false
    private lazy var gutter = ListGutter(self)
    private var hoverRects: [(Int, NSRect)] = []
    private var lastSelection = NSRange(location: 0, length: 0)
    private var draft: Draft { Draft(blocks: blocks, range: selectedRange()) }
    private var source: NSString { string as NSString }

    static func create(compact: Bool) -> BodyView {
        let view = BodyView(frame: NSRect(x: 0, y: 0, width: 440, height: 320))
        view.compact = compact
        view.isRichText = true
        view.allowsUndo = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.usesFindBar = true
        view.drawsBackground = false
        view.insertionPointColor = Ink.honey
        view.selectedTextAttributes = [.backgroundColor: Ink.select]
        view.textContainerInset = NSSize(width: compact ? 24 : 38, height: compact ? 8 : 16)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 440, height: CGFloat.greatestFiniteMagnitude)
        view.addSubview(view.gutter)
        view.setAccessibilityLabel("备忘录正文")
        return view
    }

    private func style(_ block: Block, _ r: Run) -> [NSAttributedString.Key: Any] {
        var size: CGFloat = compact ? 14 : 16
        if block.type == .title { size = compact ? 20 : 28 }
        if block.type == .heading { size = compact ? 17 : 21 }
        size += r.size == .s ? -2 : (r.size == .l ? 4 : 0)
        let weight: NSFont.Weight = r.bold ? .bold : ([.title, .heading].contains(block.type) ? .semibold : .regular)
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = compact ? 2 : 4
        para.paragraphSpacing = block.type == .title ? 12 : (compact ? 5 : 8)
        para.minimumLineHeight = ceil(size * 1.35)
        let done = block.type == .check && block.checked
        return [.font: font, .bold: r.bold, .size: r.size.rawValue, .paragraphStyle: para,
                .foregroundColor: done ? Ink.muted : Ink.text,
                .strikethroughStyle: done ? NSUnderlineStyle.single.rawValue : 0]
    }

    private func thumbnail(for id: String) -> NSAttributedString {
        let picture = NSTextAttachment()
        let maxWidth: CGFloat = max(100, min(compact ? 210 : 410, bounds.width - textContainerInset.width * 2 - 24))
        if let file = loadImage?(id),
           let src = CGImageSourceCreateWithURL(file as CFURL, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: Int(maxWidth * 2)
           ] as CFDictionary) {
            let scale = min(1, maxWidth / CGFloat(cg.width), 320 / CGFloat(cg.height))
            picture.image = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * scale,
                                                                height: CGFloat(cg.height) * scale))
        } else {
            picture.image = icon("photo.badge.arrow.down", "待下载图片", size: 28)
        }
        if let image = picture.image { picture.bounds = NSRect(origin: .zero, size: image.size) }
        return NSAttributedString(attachment: picture)
    }

    func load(_ next: [Block], reset: Bool) {
        guard !hasMarkedText() else { return }
        if reset { undoSteps.removeAll(); redoSteps.removeAll(); lastEdit = .distantPast }
        blocks = next.isEmpty ? [Block(type: .title)] : next
        render(reset ? NSRange(location: 0, length: 0) : selectedRange())
        if reset { scroll(.zero) }
    }

    private func render(_ selection: NSRange) {
        rendering = true
        defer { rendering = false }
        let result = NSMutableAttributedString(string: "")
        for (i,b) in blocks.enumerated() {
            if let id = b.attachmentId, b.type == .image {
                result.append(thumbnail(for: id))
            }
            for r in b.runs { result.append(NSAttributedString(string: r.text, attributes: style(b,r))) }
            if i+1 < blocks.count {
                result.append(NSAttributedString(string: "\n", attributes: style(b,b.runs.last ?? Run(text: ""))))
            }
        }
        textStorage?.setAttributedString(result)
        let start = min(result.length, selection.location)
        let bounded = NSRange(location: start, length: min(selection.length,result.length - start))
        setSelectedRange(bounded)
        lastSelection = bounded
        resetTyping()
        gutter.needsDisplay = true
        needsDisplay = true
    }

    private func currentLine(_ position: Int) -> Int {
        source.substring(to: min(position, source.length)).utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
    }

    private func lineRanges() -> [NSRange] {
        var pos = 0
        return string.components(separatedBy: "\n").map {
            let width = ($0 as NSString).length
            defer { pos += width + 1 }
            return NSRange(location: pos, length: width)
        }
    }

    private func run(_ text: String, _ attrs: [NSAttributedString.Key: Any]) -> Run {
        let size = Run.Size(rawValue: attrs[.size] as? String ?? "") ?? .m
        return Run(text: text, bold: attrs[.bold] as? Bool ?? false, size: size)
    }

    private func resetTyping() {
        let caret = selectedRange().location
        let i = currentLine(caret)
        guard i < blocks.count else { return }
        let b = blocks[i]
        var r = Run(text: "")
        if caret > 0, source.character(at: caret - 1) != 10,
           let a = textStorage?.attributes(at: caret - 1, effectiveRange: nil) { r = run("",a) }
        typingAttributes = style(b,r)
    }

    override func setSelectedRange(_ charRange: NSRange) {
        super.setSelectedRange(charRange)
        if !rendering && !hasMarkedText() && !blocks.isEmpty && charRange.location <= source.length {
            resetTyping()
        }
    }

    private func snapshot(_ before: Draft, typing: Bool = false) {
        if !typing || Date().timeIntervalSince(lastEdit) > 0.6 {
            undoSteps.append(before)
            if undoSteps.count > 100 { undoSteps.removeFirst() }
        }
        lastEdit = typing ? Date() : .distantPast
        redoSteps.removeAll()
    }

    private func finish(_ prev: Draft, selection: NSRange? = nil) {
        guard prev.blocks != blocks else { return }
        snapshot(prev)
        render(selection ?? prev.range)
        scrollRangeToVisible(selectedRange())
        onChange?(blocks)
    }

    func undoEdit(redo: Bool = false) {
        guard isEditable && !hasMarkedText() else { return }
        let next = redo ? redoSteps.popLast() : undoSteps.popLast()
        guard let next else { return }
        if redo { undoSteps.append(draft) } else { redoSteps.append(draft) }
        lastEdit = .distantPast
        blocks = next.blocks
        render(next.range)
        onChange?(blocks)
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        if !hasMarkedText() { lastSelection = affectedCharRange }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    private func extracted(_ range: NSRange) -> [Run] {
        var output = Block()
        textStorage?.enumerateAttributes(in: range) { attrs, part, _ in
            let text = source.substring(with: part).replacingOccurrences(of: "\u{fffc}", with: "")
            output.append(run(text,attrs))
        }
        return output.runs
    }

    override func didChangeText() {
        super.didChangeText()
        guard !rendering, isEditable else { return }
        if hasMarkedText() { markedDuringEdit = true; return }
        markedDuringEdit = false
        let ranges = lineRanges()
        let current = min(currentLine(lastSelection.location), max(blocks.count - 1,0))
        let offset = ranges.count - blocks.count
        let before = Draft(blocks: blocks, range: lastSelection)
        var updated = [Block]()
        for (i,range) in ranges.enumerated() {
            var b: Block
            if i <= current { b = blocks[i] }
            else if i <= current + offset {
                let previous = blocks[current]
                b = Block(type: previous.type.isList ? previous.type : .text)
            } else { b = blocks[i - offset] }
            let hasImage = source.substring(with: range).contains("\u{fffc}")
            if b.type == .image && !hasImage { b = Block(id:b.id) }
            b.runs = extracted(range)
            updated.append(b)
        }
        if updated != blocks {
            snapshot(before, typing: offset == 0)
            blocks = updated
            if offset != 0 { render(selectedRange()) }
            onChange?(blocks)
        }
        gutter.needsDisplay = true
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        if markedDuringEdit && !hasMarkedText() { didChangeText() }
    }

    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return }
        let i = currentLine(selectedRange().location)
        if i < blocks.count, blocks[i].type.isList, blocks[i].text.isEmpty {
            formatBlock(.text)
        } else { super.insertNewline(sender) }
    }

    override func paste(_ sender: Any?) {
        guard isEditable, let value = NSPasteboard.general.string(forType: .string) else { return }
        let clean = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "")
        insertText(clean, replacementRange: selectedRange())
    }

    func formatBlock(_ kind: Block.Kind) {
        guard isEditable, !hasMarkedText() else { return }
        let prev = draft
        let end = currentLine(NSMaxRange(prev.range))
        let first = currentLine(prev.range.location)
        guard first < blocks.count else { return }
        let target: Block.Kind = kind.isList && blocks[first].type == kind ? .text : kind
        for i in first...min(end,blocks.count - 1) where blocks[i].type != .image {
            blocks[i].type = target
            if target != .check { blocks[i].checked = false }
        }
        finish(prev)
    }

    func mark(size: Run.Size? = nil) {
        guard isEditable && !hasMarkedText(), let storage = textStorage else { return }
        let range = selectedRange()
        let index = min(currentLine(range.location),blocks.count - 1)
        if range.length == 0 {
            var r = run("", typingAttributes)
            if let size { r.size = size } else { r.bold.toggle() }
            typingAttributes = style(blocks[index],r)
            return
        }
        let bold = !(storage.attribute(.bold, at: range.location, effectiveRange: nil) as? Bool ?? false)
        if let size { storage.addAttribute(.size,value: size.rawValue, range: range) }
        else { storage.addAttribute(.bold,value: bold, range: range) }
        let prev = draft
        for (i,line) in lineRanges().enumerated() where i < blocks.count { blocks[i].runs = extracted(line) }
        finish(prev)
    }

    func addImage(_ id: String) {
        guard isEditable && !hasMarkedText() else { return }
        let prev = draft
        let i = min(currentLine(prev.range.location),blocks.count-1)
        blocks.insert(Block(type: .image, attachmentId: id), at: i+1)
        if i+2 == blocks.count { blocks.append(Block()) }
        let start = lineRanges()[i]
        finish(prev, selection: NSRange(location: NSMaxRange(start)+3,length:0))
    }

    func focusBlock(_ id: String) {
        guard let index = blocks.firstIndex(where:{ $0.id == id }), !hasMarkedText() else { return }
        let ranges = lineRanges()
        guard ranges.indices.contains(index) else { return }
        setSelectedRange(NSRange(location:ranges[index].location,length:0))
        scrollRangeToVisible(ranges[index])
    }

    func toggle(_ i: Int) {
        guard isEditable, !hasMarkedText(), i < blocks.count, blocks[i].type == .check else { return }
        let prev = draft
        blocks[i].checked.toggle()
        finish(prev)
        onCommit?()
    }

    override func layout() {
        super.layout()
        gutter.frame = NSRect(x:0,y:0,width:textContainerInset.width+3,height:bounds.height)
    }

    fileprivate func paintGutter() {
        hoverRects.removeAll()
        guard let lm = layoutManager, let container = textContainer, !hasMarkedText() else { return }
        let origin = textContainerOrigin
        lm.ensureLayout(for: container)
        var number = 0
        for (i,range) in lineRanges().enumerated() where i < blocks.count {
            let b = blocks[i]
            if b.type == .ordered { number += 1 } else { number = 0 }
            guard b.type.isList else { continue }
            let line: NSRect
            if range.location < source.length {
                let glyph = lm.glyphIndexForCharacter(at: range.location)
                line = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            } else { line = lm.extraLineFragmentUsedRect }
            let side: CGFloat = compact ? 15 : 18
            let rect = NSRect(x: origin.x - side - 3, y: origin.y + line.minY + (compact ? 2 : 3),
                              width: side, height: side)
            guard visibleRect.intersects(rect) else { continue }
            if b.type == .check {
                hoverRects.append((i,rect.insetBy(dx:-4,dy:-3)))
                let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1,dy: 1))
                if b.checked {
                    Ink.check.setFill(); circle.fill()
                    let tick = NSBezierPath()
                    tick.move(to: NSPoint(x: rect.minX + side*0.27,y: rect.midY))
                    tick.line(to: NSPoint(x: rect.midX - 0.7,y: rect.maxY - side*0.32))
                    tick.line(to: NSPoint(x: rect.maxX - side*0.24,y: rect.minY + side*0.32))
                    tick.lineWidth = 1.8; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
                    NSColor.white.setStroke(); tick.stroke()
                } else {
                    Ink.check.setStroke(); circle.lineWidth = 1.6; circle.stroke()
                }
            } else {
                let mark = b.type == .bullet ? "•" : "\(number)."
                let attrs: [NSAttributedString.Key:Any] = [.font: NSFont.systemFont(ofSize: compact ? 13 : 15), .foregroundColor: Ink.muted]
                let size = mark.size(withAttributes: attrs)
                mark.draw(at: NSPoint(x: rect.midX-size.width/2, y: rect.midY-size.height/2),withAttributes:attrs)
            }
        }
    }

    fileprivate func tryToggle(_ point: NSPoint) -> Bool {
        guard let (i,_) = hoverRects.first(where: { $0.1.contains(point) }) else { return false }
        toggle(i)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        if tryToggle(location) { return }
        super.mouseDown(with: event)
        if !hasMarkedText() { resetTyping() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onCommit?() }
        return ok
    }
}

private final class ListGutter: NSView {
    weak var editor: BodyView?
    init(_ editor: BodyView) {
        self.editor = editor
        super.init(frame:.zero)
        autoresizingMask = [.height]
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { editor?.paintGutter() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard let editor else { return }
        if !editor.tryToggle(convert(event.locationInWindow, from:nil)) {
            window?.makeFirstResponder(editor)
        }
    }
}
