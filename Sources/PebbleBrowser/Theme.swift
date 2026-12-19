import AppKit

/// The current look: colours (which follow light/dark by themselves) and sizes.
/// Every view reads from here, so one settings change restyles the whole window.
enum Look {
    nonisolated(unsafe) private static var light = Settings().palette(dark: false)
    nonisolated(unsafe) private static var dark = Settings().palette(dark: true)
    nonisolated(unsafe) private(set) static var metrics = Metrics(Settings())

    static func update(_ s: Settings) {
        light = s.palette(dark: false)
        dark = s.palette(dark: true)
        metrics = Metrics(s)
    }

    private static func dynamic(_ pick: @escaping (ThemeColors) -> String) -> NSColor {
        NSColor(name: nil) { appearance in Hex.color(pick(appearance.isDark ? dark : light)) }
    }

    private static func dynamicMix(_ a: @escaping (ThemeColors) -> String, _ b: @escaping (ThemeColors) -> String,
                                   _ t: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let p = appearance.isDark ? dark : light
            return Hex.color(Hex.mix(a(p), b(p), t))
        }
    }

    static let bg = dynamic(\.bg)
    static let raised = dynamic(\.raised)
    static let fg = dynamic(\.fg)
    static let field = dynamic(\.field)
    static let menu = dynamic(\.menu)
    static let accent = dynamic(\.accent)
    static let hover = dynamicMix(\.bg, \.fg, 0.08)
    static let pressed = dynamicMix(\.bg, \.fg, 0.14)
    static let fieldHover = dynamicMix(\.field, \.fg, 0.05)
    static let fgSecondary = dynamicMix(\.fg, \.bg, 0.38)
    static let fgTertiary = dynamicMix(\.fg, \.bg, 0.6)
    /// Titles of tabs that aren't selected: close to full contrast, a step below the selected tab.
    static let fgTab = dynamicMix(\.fg, \.bg, 0.2)
    static let divider = dynamicMix(\.bg, \.fg, 0.14)
    /// Between tabs: stronger than other dividers so it reads clearly on every theme.
    static let tabDivider = dynamicMix(\.bg, \.fg, 0.32)
    static let inactiveLight = dynamicMix(\.bg, \.fg, 0.2)
}

/// Sizes from the Corners and Spacing settings.
struct Metrics {
    let radius: CGFloat
    let pad: CGFloat
    let gap: CGFloat
    let tabRow: CGFloat
    let toolbarRow: CGFloat
    let bookmarksRow: CGFloat
    let field: CGFloat
    let button: CGFloat

    init(_ s: Settings) {
        switch s.corners {
        case .square: radius = 0
        case .small: radius = 5
        case .medium: radius = 9
        case .large: radius = 14
        }
        switch s.density {
        case .compact: (pad, gap, tabRow, toolbarRow, bookmarksRow, field, button) = (6, 4, 34, 40, 28, 28, 26)
        case .normal: (pad, gap, tabRow, toolbarRow, bookmarksRow, field, button) = (10, 6, 42, 48, 32, 32, 30)
        case .roomy: (pad, gap, tabRow, toolbarRow, bookmarksRow, field, button) = (14, 8, 50, 56, 36, 36, 34)
        }
    }

    /// Corner radius for something of a given height, never more than half of it.
    func radius(for height: CGFloat) -> CGFloat { min(radius, height / 2) }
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
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let scale = min(rect.width / image.size.width, rect.height / image.size.height)
            let w = image.size.width * scale, h = image.size.height * scale
            image.draw(in: NSRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h))
            return true
        }
    }
}

/// A borderless button with a rounded hover highlight.
@MainActor
class HoverButton: NSButton {
    var menuProvider: (() -> NSMenu?)?
    var cornerRadius: CGFloat? { didSet { needsDisplay = true } }
    var hoverColor: NSColor = Look.hover
    private var hovering = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        wantsLayer = true
        contentTintColor = Look.fg
        focusRingType = .none
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.3 } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = cornerRadius ?? Look.metrics.radius(for: bounds.height)
        let down = isHighlighted && isEnabled
        layer?.backgroundColor = down ? Look.pressed.cgColor : (hovering && isEnabled ? hoverColor.cgColor : nil)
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

/// A square icon-only toolbar button. All share one size (from Spacing) and one icon size.
@MainActor
final class ToolbarButton: HoverButton {
    private var symbolName: String?

    init(symbol: String?, label: String) {
        super.init(frame: .zero)
        symbolName = symbol
        if let symbol { image = Icons.symbol(symbol) }
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        toolTip = label
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setSymbol(_ name: String, tint: NSColor? = nil) {
        if name != symbolName { image = Icons.symbol(name); symbolName = name }
        contentTintColor = tint ?? Look.fg
    }

    override var intrinsicContentSize: NSSize { NSSize(width: Look.metrics.button, height: Look.metrics.button) }
}
