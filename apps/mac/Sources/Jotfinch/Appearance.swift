import AppKit

enum ThemeMode: String, CaseIterable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum Ink {
    static func color(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
    static let pill = color(0xF8F9FB, 0x26272B)
    static let card = color(0xFFFFFF, 0x232428)
    static let track = color(0xE8EAEE, 0x38393F)
    static let line = color(0xDFE1E6, 0x37393E)
    static func folder(_ name: String) -> NSColor {
        let rgb = Folder.colorCode(for:name)
        return color(rgb,rgb)
    }
    static let paper = color(0xFFFFFF, 0x191A1D)
    static let pane = color(0xF0F1F3, 0x141517)
    static let sidebar = color(0xF0F1F3, 0x141517)
    static let select = color(0xFFF2C4, 0x443819)
    static let highlight = color(0xFFE484, 0x685515)
    static let honey = color(0x926600, 0xFFCF3C)
    static let check = color(0xE8B807, 0xE8B807)
    static let checkInk = color(0x392D00, 0x392D00)
    static let text = color(0x191B20, 0xF5F5F6)
    static let muted = color(0x60636A, 0xB6B8BF)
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
    if let image = FinchArt.symbol(name, size:size + 4) { return image }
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

final class PillCell: NSButtonCell {
    var horizontalPadding: CGFloat = 14
    var iconSpacing: CGFloat = 6

    private func measuredTitleSize() -> NSSize {
        let activeFont = font ?? .systemFont(ofSize: 13, weight: .medium)
        let size = (title as NSString).size(withAttributes: [.font: activeFont])
        return NSSize(width: ceil(size.width), height: ceil(size.height))
    }

    func layoutRects(for bounds: NSRect) -> (image: NSRect, title: NSRect) {
        let hasImage = image != nil && imagePosition != .noImage
        let hasTitle = !title.isEmpty && imagePosition != .imageOnly
        let imageSize = hasImage ? (image?.size ?? .zero) : .zero
        let titleSize = hasTitle ? measuredTitleSize() : .zero
        let imageY = bounds.minY + round(bounds.height - imageSize.height) / 2
        let titleY = bounds.minY + round(bounds.height - titleSize.height) / 2

        if hasImage && hasTitle {
            let pad = horizontalPadding
            let gap = iconSpacing
            let available = max(0, bounds.width - pad * 2)
            let maxTitleWidth = max(0, available - imageSize.width - gap)
            let titleWidth = min(titleSize.width, maxTitleWidth)
            let groupWidth = imageSize.width + gap + titleWidth
            let startX: CGFloat
            switch alignment {
            case .left:
                startX = bounds.minX + pad
            case .right:
                startX = max(bounds.minX + pad, bounds.maxX - pad - groupWidth)
            default:
                startX = bounds.minX + max(pad, round(bounds.width - groupWidth) / 2)
            }
            let imgRect = NSRect(x: startX, y: imageY, width: imageSize.width, height: imageSize.height)
            let ttlX = imgRect.maxX + gap
            let clampedTitleWidth = min(titleWidth, max(0, bounds.maxX - pad - ttlX))
            let ttlRect = NSRect(x: ttlX, y: titleY, width: clampedTitleWidth, height: titleSize.height)
            return (imgRect, ttlRect)
        } else if hasImage {
            let imgX = bounds.minX + round(bounds.width - imageSize.width) / 2
            let imgRect = NSRect(x: imgX, y: imageY, width: imageSize.width, height: imageSize.height)
            return (imgRect, .zero)
        } else if hasTitle {
            let pad = horizontalPadding
            let available = max(0, bounds.width - pad * 2)
            let titleWidth = min(titleSize.width, available)
            let ttlX: CGFloat
            switch alignment {
            case .left:
                ttlX = bounds.minX + pad
            case .right:
                ttlX = max(bounds.minX + pad, bounds.maxX - pad - titleWidth)
            default:
                ttlX = bounds.minX + max(pad, round(bounds.width - titleWidth) / 2)
            }
            let clampedTitleWidth = min(titleWidth, max(0, bounds.maxX - pad - ttlX))
            let ttlRect = NSRect(x: ttlX, y: titleY, width: clampedTitleWidth, height: titleSize.height)
            return (.zero, ttlRect)
        }
        return (.zero, .zero)
    }

    override func imageRect(forBounds rect: NSRect) -> NSRect {
        layoutRects(for: rect).image
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        layoutRects(for: rect).title
    }

    override func cellSize(forBounds rect: NSRect) -> NSSize {
        let hasImage = image != nil && imagePosition != .noImage
        let hasTitle = !title.isEmpty && imagePosition != .imageOnly
        let imageSize = hasImage ? (image?.size ?? .zero) : .zero
        let titleSize = hasTitle ? measuredTitleSize() : .zero
        let width: CGFloat
        if hasImage && hasTitle {
            width = horizontalPadding * 2 + imageSize.width + iconSpacing + titleSize.width
        } else if hasImage {
            width = horizontalPadding * 2 + imageSize.width
        } else if hasTitle {
            width = horizontalPadding * 2 + titleSize.width
        } else {
            width = horizontalPadding * 2
        }
        let height = max(24, max(imageSize.height, titleSize.height) + 8)
        return NSSize(width: min(rect.width, ceil(width)), height: min(rect.height, ceil(height)))
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let layout = layoutRects(for: cellFrame)
        let baseTint = (controlView as? NSButton)?.contentTintColor ?? Ink.text
        let alpha: CGFloat = isEnabled ? 1 : 0.45

        if let image, !layout.image.isEmpty {
            if image.isTemplate, let ctx = NSGraphicsContext.current?.cgContext {
                let layerRect = layout.image.insetBy(dx: -1, dy: -1)
                NSGraphicsContext.saveGraphicsState()
                ctx.setAlpha(alpha)
                ctx.beginTransparencyLayer(in: layerRect, auxiliaryInfo: nil)
                image.draw(in: layout.image, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                baseTint.setFill()
                layerRect.fill(using: .sourceIn)
                ctx.endTransparencyLayer()
                NSGraphicsContext.restoreGraphicsState()
            } else {
                image.draw(in: layout.image, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            }
        }

        if !layout.title.isEmpty {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = lineBreakMode
            style.alignment = .left
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: isEnabled ? baseTint : baseTint.withAlphaComponent(alpha),
                .paragraphStyle: style
            ]
            (title as NSString).draw(in: layout.title, withAttributes: attrs)
        }
    }
}

/// A flat AppKit button with its native keyboard and accessibility behavior.
final class Pill: NSButton {
    override class var cellClass: AnyClass? {
        get { PillCell.self }
        set {}
    }

    private var pillCell: PillCell? { cell as? PillCell }
    var tint = NSColor.clear { didSet { needsDisplay = true } }
    var radius: CGFloat = 100
    var border = NSColor.clear
    var horizontalPadding: CGFloat {
        get { pillCell?.horizontalPadding ?? 14 }
        set {
            pillCell?.horizontalPadding = newValue
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var iconSpacing: CGFloat {
        get { pillCell?.iconSpacing ?? 6 }
        set {
            pillCell?.iconSpacing = newValue
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    private var callback: ((Pill) -> Void)?
    convenience init(_ text: String, symbol: String? = nil, help: String? = nil,
                     size: CGFloat = 13, action: @escaping (Pill) -> Void) {
        self.init(frame:.zero)
        callback = action
        target = self
        self.action = #selector(performAction)
        isBordered = false
        bezelStyle = .accessoryBarAction
        alignment = .center
        title = text
        font = .systemFont(ofSize:size, weight:.medium)
        contentTintColor = Ink.text
        cell?.lineBreakMode = .byTruncatingTail
        if let symbol {
            image = icon(symbol,help ?? text,size:size+1)
            imagePosition = text.isEmpty ? .imageOnly : .imageLeft
        } else {
            imagePosition = .noImage
        }
        if let help { toolTip = help; setAccessibilityLabel(help) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func performAction() { callback?(self) }
    override func draw(_ dirtyRect: NSRect) {
        let r = min(radius,bounds.height/2)
        let path = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:r,yRadius:r)
        (isHighlighted && isEnabled ? Ink.track : tint).setFill()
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
