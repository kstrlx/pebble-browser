import AppKit

/// Colours for the window chrome. Two tones like Chrome: a darker tab strip,
/// and a lighter toolbar that the selected tab blends into.
@MainActor
enum Palette {
    static let strip = dynamic(light: (0.871, 0.882, 0.902), dark: (0.125, 0.129, 0.141))
    static let toolbar = dynamic(light: (1, 1, 1), dark: (0.208, 0.212, 0.227))
    static let field = dynamic(light: (0.945, 0.953, 0.957), dark: (0.125, 0.129, 0.141))
    static let hover = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.09) : NSColor(white: 0, alpha: 0.07) }
    static let pressed = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.15) : NSColor(white: 0, alpha: 0.12) }
    static let icon = NSColor(name: nil) { $0.isDark ? NSColor(white: 0.86, alpha: 1) : NSColor(white: 0.27, alpha: 1) }
    static let divider = NSColor(name: nil) { $0.isDark ? NSColor(white: 1, alpha: 0.12) : NSColor(white: 0, alpha: 0.12) }

    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let c = appearance.isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        }
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

/// Every icon in the chrome goes through here, so they all draw at the same size.
@MainActor
enum Icons {
    /// Size of every toolbar, tab, bookmark and extension icon, in points.
    nonisolated static let size: CGFloat = 16

    static func symbol(_ name: String, pointSize: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage {
        let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
        return base.withSymbolConfiguration(.init(pointSize: pointSize, weight: weight)) ?? base
    }

    /// Redraws any image (favicon, extension icon) into a square of `side` points,
    /// keeping its proportions and staying sharp on Retina screens.
    static func fit(_ image: NSImage?, side: CGFloat = size) -> NSImage? {
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let box = NSSize(width: side, height: side)
        return NSImage(size: box, flipped: false) { rect in
            let scale = min(rect.width / image.size.width, rect.height / image.size.height)
            let drawn = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: (rect.width - drawn.width) / 2, y: (rect.height - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
            return true
        }
    }
}

/// A borderless button with a rounded hover highlight, like Chrome's toolbar buttons.
@MainActor
class HoverButton: NSButton {
    var menuProvider: (() -> NSMenu?)?
    var cornerRadius: CGFloat = 6 { didSet { layer?.cornerRadius = cornerRadius } }
    private var hovering = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        contentTintColor = Palette.icon
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.35 } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let down = isHighlighted && isEnabled
        layer?.backgroundColor = down ? Palette.pressed.cgColor : (hovering && isEnabled ? Palette.hover.cgColor : nil)
    }
    override func highlight(_ flag: Bool) { super.highlight(flag); needsDisplay = true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

/// A square icon-only toolbar button. All of them share one size and icon size.
@MainActor
final class ToolbarButton: HoverButton {
    init(symbol: String?, label: String, side: CGFloat = 28) {
        super.init(frame: .zero)
        if let symbol { image = Icons.symbol(symbol) }
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        toolTip = label
        setAccessibilityLabel(label)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setSymbol(_ name: String, tint: NSColor? = nil) {
        image = Icons.symbol(name)
        contentTintColor = tint ?? Palette.icon
    }
}
