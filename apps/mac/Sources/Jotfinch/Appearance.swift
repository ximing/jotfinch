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
    static let paper = color(0xFFFEFA, 0x222221)
    static let pane = color(0xFAF9F5, 0x272725)
    static let sidebar = color(0xF3F2ED, 0x1F1F1D)
    static let select = color(0xFCE5A8, 0x644A18)
    static let honey = color(0xA76803, 0xF8CC70)
    static let check = color(0xD49720, 0xD59928)
    static let text = color(0x282721, 0xF0EFE8)
    static let muted = color(0x77756C, 0xA7A59E)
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
