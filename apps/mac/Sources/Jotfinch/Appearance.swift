import AppKit

enum Ink {
    static func color(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
    static let pill = color(0xFDFDFE, 0x2E3036)
    static let card = color(0xFFFFFF, 0x27292F)
    static let track = color(0xE9EAEE, 0x414248)
    static let line = color(0xE3E5EA, 0x34353B)
    static func folder(_ name: String) -> NSColor {
        let rgb = Folder.colorCode(for:name)
        return color(rgb,rgb)
    }
    static let paper = color(0xFFFFFF, 0x222326)
    static let pane = color(0xF2F3F5, 0x191A1E)
    static let sidebar = color(0xF2F3F5, 0x202125)
    static let select = color(0xF5EECF, 0x564823)
    static let honey = color(0xA56D00, 0xFFCE49)
    static let check = color(0xE8B807, 0xF0C421)
    static let text = color(0x202226, 0xF3F4F6)
    static let muted = color(0x686B72, 0xB1B3BA)
}

class Paper: NSView {
    var fill = Ink.paper
    convenience init(_ fill: NSColor) {
        self.init(frame: .zero)
        self.fill = fill
    }
    override func draw(_ rect: NSRect) { fill.setFill(); bounds.fill() }
}

@MainActor
func icon(_ name: String, _ description: String = "", size: CGFloat = 15) -> NSImage {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
    return NSImage(systemSymbolName: name, accessibilityDescription: description)?
        .withSymbolConfiguration(config) ?? NSImage()
}

@MainActor
func label(_ title: String, _ size: CGFloat, _ color: NSColor = Ink.text,
           weight: NSFont.Weight = .regular) -> NSTextField {
    let v = NSTextField(labelWithString: title)
    v.textColor = color
    v.lineBreakMode = .byTruncatingTail
    v.maximumNumberOfLines = 1
    v.font = .systemFont(ofSize: size, weight: weight)
    v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return v
}

final class Tool: NSButton {
    private var callback: ((Tool) -> Void)?
    convenience init(_ symbol: String, _ help: String, action: @escaping (Tool) -> Void) {
        self.init(frame: .zero)
        callback = action
        target = self
        self.action = #selector(performTool)
        title = ""
        image = icon(symbol, help)
        toolTip = help
        setAccessibilityLabel(help)
        imagePosition = .imageOnly
        bezelStyle = .accessoryBarAction
        isBordered = false
        contentTintColor = Ink.text
        widthAnchor.constraint(equalToConstant: 30).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
    }
    @objc private func performTool() { callback?(self) }
    func show(_ menu: NSMenu) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.minY - 4), in: self)
    }
}

final class Choice: NSMenuItem {
    private var callback: (() -> Void)?
    convenience init(_ title: String, on: Bool = false, action: @escaping () -> Void) {
        self.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
        state = on ? .on : .off
        callback = action
    }
    @objc private func choose() { callback?() }
}

extension NSView {
    func pin(_ content: NSView, insets: NSEdgeInsets = .init()) {
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            content.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom)
        ])
    }
}

/// A flat AppKit button with its native keyboard and accessibility behavior.
final class Pill: NSButton {
    var tint = NSColor.clear { didSet { needsDisplay = true } }
    var radius: CGFloat = 100
    var border = NSColor.clear
    private var callback: ((Pill) -> Void)?
    convenience init(_ text: String, symbol: String? = nil, help: String? = nil,
                     size: CGFloat = 13, action: @escaping (Pill) -> Void) {
        self.init(frame:.zero)
        callback = action
        target = self
        self.action = #selector(performAction)
        isBordered = false
        bezelStyle = .accessoryBarAction
        title = symbol != nil && !text.isEmpty ? "  " + text : text
        font = .systemFont(ofSize:size, weight:.medium)
        contentTintColor = Ink.text
        cell?.lineBreakMode = .byTruncatingTail
        if let symbol {
            image = icon(symbol,help ?? text,size:size+1)
            imagePosition = text.isEmpty ? .imageOnly : .imageLeft
        }
        if let help { toolTip = help; setAccessibilityLabel(help) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func performAction() { callback?(self) }
    override func draw(_ dirtyRect: NSRect) {
        let r = min(radius,bounds.height/2)
        let path = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:r,yRadius:r)
        (isHighlighted ? Ink.track : tint).setFill()
        path.fill()
        border.setStroke()
        path.stroke()
        super.draw(dirtyRect)
    }

    func show(_ menu: NSMenu) {
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:isFlipped ? bounds.maxY+4 : -4),in:self)
    }
}

final class RoundedPaper: Paper {
    var radius: CGFloat = 100
    var border = NSColor.clear
    override func draw(_ rect: NSRect) {
        let r = min(radius,bounds.height/2)
        let path = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:r,yRadius:r)
        fill.setFill()
        path.fill()
        border.setStroke()
        path.stroke()
    }
}
