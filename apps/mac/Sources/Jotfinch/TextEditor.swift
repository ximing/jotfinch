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
    var pasteSource: () -> NSPasteboard = { .general }
    var importImages: ((NSPasteboard) throws -> [String])?
    var importFailed: ((Error) -> Void)?
    private var dropMarker: NSRect? {
        didSet {
            if let oldValue { setNeedsDisplay(oldValue) }
            if let dropMarker { setNeedsDisplay(dropMarker) }
        }
    }
    var onCommit: (() -> Void)?
    var compact = false
    var listIndent: CGFloat { compact ? 0 : 29 }
    private(set) var preview: ImagePreview?
    private var pressedImage: ImageHit?
    private var highlightedImage: NSRange?
    private var imageWidth: CGFloat = 0
    private var availableImageWidth: CGFloat {
        max(100,min(compact ? 210 : 410,bounds.width-textContainerInset.width*2-24))
    }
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
        view.textContainerInset = NSSize(width: compact ? 24 : 38, height: compact ? 8 : 10)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 440, height: CGFloat.greatestFiniteMagnitude)
        view.registerForDraggedTypes(view.acceptableDragTypes)
        view.addSubview(view.gutter)
        view.setAccessibilityLabel("备忘录正文")
        return view
    }

    private func style(_ block: Block, _ r: Run) -> [NSAttributedString.Key: Any] {
        var size: CGFloat = compact ? 14 : 16
        if block.type == .title { size = compact ? 20 : 26 }
        if block.type == .heading { size = compact ? 17 : 20 }
        size += r.size == .s ? -2 : (r.size == .l ? 4 : 0)
        let weight: NSFont.Weight = r.bold ? .bold : ([.title, .heading].contains(block.type) ? .semibold : .regular)
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let para = NSMutableParagraphStyle()
        if block.type.isList {
            para.firstLineHeadIndent = listIndent
            para.headIndent = listIndent
        }
        para.lineSpacing = compact ? 2 : 3
        para.paragraphSpacing = block.type == .title ? 12 : (compact ? 5 : 8)
        para.minimumLineHeight = ceil(size * 1.35)
        let done = block.type == .check && block.checked
        return [.font: font, .bold: r.bold, .size: r.size.rawValue, .paragraphStyle: para,
                .foregroundColor: done ? Ink.muted : Ink.text,
                .strikethroughStyle: done ? NSUnderlineStyle.single.rawValue : 0]
    }

    private func thumbnail(for id: String) -> NSAttributedString {
        let picture = NSTextAttachment()
        let maxWidth = availableImageWidth
        imageWidth = maxWidth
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
        let image = NSMutableAttributedString(attachment:picture)
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = compact ? 8 : 13
        image.addAttribute(.paragraphStyle,value:paragraph,range:NSRange(location:0,length:image.length))
        return image
    }

    func load(_ next: [Block], reset: Bool) {
        guard !hasMarkedText() else { return }
        if reset { closePreview(); pressedImage = nil; undoSteps.removeAll(); redoSteps.removeAll(); lastEdit = .distantPast }
        blocks = next.isEmpty ? [Block(type: .title)] : next
        render(reset ? NSRange(location: 0, length: 0) : selectedRange())
        if reset { scroll(.zero) }
    }

    func fitImages() {
        guard !inLiveResize, !hasMarkedText(), !rendering, imageWidth > 0,
              availableImageWidth != imageWidth, blocks.contains(where:{ $0.type == .image }) else { return }
        let previous = highlightedImage
        render(selectedRange())
        highlightedImage = previous
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        fitImages()
    }

    private func render(_ selection: NSRange) {
        clearHighlight()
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
        clearHighlight()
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
            snapshot(before,typing:offset == 0 && lastSelection.length == 0)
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

    /// A standalone image is one edit. Never merge its deletion with typing
    /// adjacent text or leave the paragraph separator behind as a blank row.
    private func deleteImage(backward: Bool) -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        let previous = draft
        let selection = previous.range
        guard selection.length <= 1 else { return false }
        let lines = lineRanges()
        var index = currentLine(selection.location)
        guard blocks.indices.contains(index), lines.count == blocks.count else { return false }
        if backward, selection.length == 0, selection.location == lines[index].location, index > 0 {
            index -= 1
        } else {
            let position = lines[index].location + ((backward && selection.length == 0) ? 1 : 0)
            guard selection.location == position else { return false }
        }
        guard blocks[index].type == .image, lines[index].length == 1 else { return false }
        blocks.remove(at:index)
        if blocks.isEmpty { blocks.append(Block()) }
        finish(previous,selection:NSRange(location:lines[index].location,length:0))
        return true
    }

    override func deleteBackward(_ sender: Any?) {
        if isEditable, !deleteImage(backward:true) { super.deleteBackward(sender) }
    }

    override func deleteForward(_ sender: Any?) {
        if isEditable, !deleteImage(backward:false) { super.deleteForward(sender) }
    }

    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return }
        let i = currentLine(selectedRange().location)
        if i < blocks.count, blocks[i].type.isList, blocks[i].text.isEmpty {
            formatBlock(.text)
        } else { super.insertNewline(sender) }
    }

    // Finder advertises both a file URL and plain text with the display name.
    // Give the file representation priority in every entry point, even when
    // AppKit selected a different representation for the paste command.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        ImageImport.readableTypes + super.readablePasteboardTypes
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        ImageImport.readableTypes + super.acceptableDragTypes
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(paste(_:)) { return isEditable }
        return super.validateMenuItem(item)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) { return isEditable }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        _ = readSelection(from:pasteSource())
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        readSelection(from:board)
    }

    override func readSelection(from board: NSPasteboard) -> Bool {
        guard isEditable else { return false }
        if hasMarkedText() { unmarkText() }
        if ImageImport.canRead(board) { return insertImages(from:board,at:selectedRange()) }
        guard let value = board.string(forType:.string) else { return false }
        let clean = value.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            .replacingOccurrences(of:"\0",with:"").replacingOccurrences(of:"\u{fffc}",with:"")
        guard !clean.isEmpty else { return false }
        insertText(clean,replacementRange:selectedRange())
        return true
    }

    private func insertImages(from board: NSPasteboard, at range: NSRange) -> Bool {
        guard isEditable, !hasMarkedText(), let importImages else { return false }
        do {
            let ids = try importImages(board)
            return addImages(ids,replacing:range)
        } catch {
            importFailed?(error)
            return false
        }
    }

    private func dropIndex(_ sender: NSDraggingInfo) -> Int {
        let point = convert(sender.draggingLocation,from:nil)
        return min(source.length,characterIndexForInsertion(at:point))
    }

    private func acceptsImages(_ sender: NSDraggingInfo) -> Bool {
        isEditable && !hasMarkedText() && importImages != nil && sender.draggingSourceOperationMask.contains(.copy)
    }

    private func trackImages(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsImages(sender) else { dropMarker = nil; return [] }
        let index = dropIndex(sender)
        if let window {
            let cursor = firstRect(forCharacterRange:NSRange(location:index,length:0),actualRange:nil)
            let local = convert(window.convertFromScreen(cursor),from:nil)
            dropMarker = NSRect(x:local.minX,y:local.minY,width:2,height:max(18,min(40,local.height)))
        }
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ImageImport.canRead(sender.draggingPasteboard) { return trackImages(sender) }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ImageImport.canRead(sender.draggingPasteboard) {
            if let event = NSApp.currentEvent, event.window === window { autoscroll(with:event) }
            return trackImages(sender)
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropMarker = nil
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if ImageImport.canRead(sender.draggingPasteboard) { return acceptsImages(sender) }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropMarker = nil
        let board = sender.draggingPasteboard
        guard ImageImport.canRead(board) else { return super.performDragOperation(sender) }
        guard acceptsImages(sender) else { return false }
        // A drop inserts at the mouse. A selection elsewhere is never deleted.
        let range = NSRange(location:dropIndex(sender),length:0)
        guard insertImages(from:board,at:range) else { return false }
        window?.makeFirstResponder(self)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let marker = dropMarker { Ink.honey.setFill(); marker.fill() }
        if let range = highlightedImage, NSMaxRange(range) <= source.length,
           let manager = layoutManager, let container = textContainer {
            let glyphs = manager.glyphRange(forCharacterRange:range,actualCharacterRange:nil)
            let origin = textContainerOrigin
            let rect = manager.boundingRect(forGlyphRange:glyphs,in:container)
                .offsetBy(dx:origin.x,dy:origin.y).insetBy(dx:-2,dy:-2)
            Ink.check.setStroke()
            let path = NSBezierPath(roundedRect:rect,xRadius:5,yRadius:5)
            path.lineWidth = 3
            path.stroke()
        }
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

    /// Each image occupies one paragraph in the shared document. Keep the
    /// two outer fragments of a replacement with their original formatting,
    /// plus the IDs of all paragraphs not split by this edit.
    @discardableResult
    func addImages(_ ids: [String], replacing range: NSRange) -> Bool {
        guard isEditable, !hasMarkedText(), !ids.isEmpty, range.location <= source.length,
              range.length <= source.length - range.location else { return false }
        let before = draft
        let lines = lineRanges()
        let first = currentLine(range.location)
        let last = currentLine(NSMaxRange(range))
        guard lines.count == blocks.count, blocks.indices.contains(first), blocks.indices.contains(last) else { return false }

        func fragment(_ i: Int, from start: Int, to end: Int) -> Block? {
            guard end > start else { return nil }
            let part = NSRange(location:start,length:end-start)
            var result = blocks[i]
            if result.type == .image && start > lines[i].location {
                result = Block(id:result.id)
            }
            result.runs = extracted(part)
            return result
        }

        let left = fragment(first,from:lines[first].location,to:range.location)
        var right = fragment(last,from:NSMaxRange(range),to:NSMaxRange(lines[last]))
        if let left, right?.id == left.id { right?.id = newID() }
        var inserted = [Block]()
        if let left { inserted.append(left) }
        inserted += ids.map { Block(type:.image,attachmentId:$0) }
        let afterImages = first + inserted.count
        if let right { inserted.append(right) }
        blocks.replaceSubrange(first...last,with:inserted)
        if afterImages == blocks.count { blocks.append(Block()) }

        // UTF-16: every attachment is one object character plus a newline.
        let caret = lines[first].location + (left == nil ? 0 : range.location - lines[first].location + 1) + 2 * ids.count
        finish(before,selection:NSRange(location:caret,length:0))
        onCommit?()
        return true
    }

    func clearHighlight() {
        layoutManager?.removeTemporaryAttribute(.backgroundColor,forCharacterRange:NSRange(location:0,length:source.length))
        if highlightedImage != nil { highlightedImage = nil; needsDisplay = true }
    }

    func highlight(_ term: String, in id: String) {
        clearHighlight()
        guard !term.isEmpty, !hasMarkedText(), let index = blocks.firstIndex(where:{ $0.id == id }) else { return }
        let lines = lineRanges()
        guard lines.indices.contains(index) else { return }
        let range = lines[index]
        let match = source.range(of:term,options:[.caseInsensitive,.diacriticInsensitive],range:range)
        if match.location != NSNotFound {
            layoutManager?.addTemporaryAttribute(.backgroundColor,value:Ink.highlight,forCharacterRange:match)
            setSelectedRange(NSRange(location:match.location,length:0))
            scrollRangeToVisible(match)
        } else if blocks[index].type == .image {
            highlightedImage = range
            focusBlock(id)
            needsDisplay = true
        }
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
        gutter.frame = NSRect(x:0,y:0,width:textContainerInset.width+3+listIndent,height:bounds.height)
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
            let side: CGFloat = compact ? 15 : 21
            let rect = NSRect(x: origin.x + listIndent - side - 3, y: origin.y + line.minY + (compact ? 2 : 1),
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
                    Ink.checkInk.setStroke(); tick.stroke()
                } else {
                    Ink.muted.setStroke(); circle.lineWidth = 1.1; circle.stroke()
                }
            } else {
                let mark = b.type == .bullet ? "•" : "\(number)."
                let attrs: [NSAttributedString.Key:Any] = [.font: NSFont.systemFont(ofSize: compact ? 13 : 15), .foregroundColor: Ink.muted]
                let size = mark.size(withAttributes: attrs)
                mark.draw(at: NSPoint(x: rect.midX-size.width/2, y: rect.midY-size.height/2),withAttributes:attrs)
            }
        }
    }

    private func tryToggle(_ point: NSPoint) -> Bool {
        guard let (i,_) = hoverRects.first(where: { $0.1.contains(point) }) else { return false }
        toggle(i)
        return true
    }

    private struct ImageHit {
        let id: String
        let range: NSRange
        let rect: NSRect
        let image: NSImage
    }

    private func imageHit(at point: NSPoint) -> ImageHit? {
        guard let manager = layoutManager, let container = textContainer, source.length > 0 else { return nil }
        let origin = textContainerOrigin
        let relative = NSPoint(x:point.x-origin.x,y:point.y-origin.y)
        let glyph = manager.glyphIndex(for:relative,in:container)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let index = manager.characterIndexForGlyph(at:glyph)
        guard index < source.length,
              let attachment = textStorage?.attribute(.attachment,at:index,effectiveRange:nil) as? NSTextAttachment,
              let image = attachment.image else { return nil }
        let rect = manager.boundingRect(forGlyphRange:NSRange(location:glyph,length:1),in:container)
        let row = currentLine(index)
        guard rect.contains(relative), blocks.indices.contains(row), let id = blocks[row].attachmentId else { return nil }
        return ImageHit(id:id,range:NSRange(location:index,length:1),
                        rect:rect.offsetBy(dx:origin.x,dy:origin.y),image:image)
    }

    private func useImage(_ id: String, action: (ImageFile) throws -> Void) {
        do {
            guard blocks.contains(where:{ $0.attachmentId == id }), let url = loadImage?(id) else {
                throw ImageImport.ImportError.unavailable
            }
            try action(ImageFile(id:id,url:url))
        } catch { importFailed?(error) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { closePreview() }
        super.viewWillMove(toWindow:newWindow)
    }

    func closePreview() {
        preview?.close()
        preview = nil
    }

    private func previewImage(_ id: String) {
        useImage(id) { file in
            closePreview()
            let panel = try ImagePreview(file:file)
            preview = panel
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let hit = imageHit(at:convert(event.locationInWindow,from:nil)) else { return super.menu(for:event) }
        let menu = NSMenu()
        let id = hit.id
        menu.addItem(Choice("预览图片") { [weak self] in self?.previewImage(id) })
        menu.addItem(Choice("复制原图") { [weak self] in self?.useImage(id) { try $0.copy(to:.general) } })
        menu.addItem(Choice("图片另存为…") { [weak self] in self?.useImage(id) { try $0.saveAs() } })
        return menu
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, !hasMarkedText(), let panel = window as? QuickPanel { panel.close(); return }
        let range = selectedRange()
        if event.keyCode == 49, event.modifierFlags.intersection([.command,.control,.option]).isEmpty,
           range.length == 1, range.location < source.length, source.character(at:range.location) == 0xfffc,
           let id = blocks[currentLine(range.location)].attachmentId {
            previewImage(id)
            return
        }
        super.keyDown(with:event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let hit = pressedImage else { super.mouseDragged(with:event); return }
        pressedImage = nil
        useImage(hit.id) { file in
            let promise = ImagePromise(file:file)
            let item = NSDraggingItem(pasteboardWriter:promise.provider())
            item.setDraggingFrame(hit.rect,contents:hit.image)
            beginDraggingSession(with:[item],event:event,source:promise)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if pressedImage != nil { pressedImage = nil; return }
        super.mouseUp(with:event)
    }

    override func mouseDown(with event: NSEvent) {
        let location = convert(event.locationInWindow,from:nil)
        pressedImage = imageHit(at:location)
        if let hit = pressedImage {
            window?.makeFirstResponder(self)
            setSelectedRange(hit.range)
            if event.clickCount == 2 { previewImage(hit.id) }
            return
        }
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
    // The marker layer overlaps ordinary text. BodyView routes clicks on both.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
