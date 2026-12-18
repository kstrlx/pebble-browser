import AppKit
import WebKit

/// A view filled with a colour that follows light/dark mode and the theme.
final class ColorView: NSView {
    var color: () -> NSColor { didSet { needsDisplay = true } }
    init(_ color: @escaping () -> NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color().cgColor }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, image: NSImage? = nil, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.image = image
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { handler() }
}

/// A one-line label that truncates with … and never draws outside its frame.
@MainActor
func makeLabel(size: CGFloat = 12.5, weight: NSFont.Weight = .regular) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = .systemFont(ofSize: size, weight: weight)
    label.lineBreakMode = .byTruncatingTail
    label.usesSingleLineMode = true
    label.maximumNumberOfLines = 1
    label.cell?.truncatesLastVisibleLine = true
    label.cell?.wraps = false
    return label
}

// MARK: - Window buttons

/// Close / minimise / zoom drawn by Pebble: macOS colours or GNOME-style round buttons.
@MainActor
final class WindowButtons: NSView {
    var style: Settings.WindowButtons = .macOS { didSet { rebuild() } }
    private var controls: [WindowControl] = []
    private var hovering = false { didSet { controls.forEach { $0.needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        rebuild()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controls.forEach { $0.needsDisplay = true } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var width: CGFloat { style == .gnome ? 3 * 24 + 2 * 8 : 3 * 12 + 2 * 8 }

    private func rebuild() {
        controls.forEach { $0.removeFromSuperview() }
        let kinds: [WindowControl.Kind] = style == .gnome ? [.minimize, .zoom, .close] : [.close, .minimize, .zoom]
        controls = kinds.map { WindowControl(kind: $0, owner: self) }
        controls.forEach(addSubview)
        needsLayout = true
    }

    fileprivate var isHovering: Bool { hovering }
    fileprivate var gnome: Bool { style == .gnome }

    override func layout() {
        let side: CGFloat = gnome ? 24 : 12
        var x: CGFloat = 0
        for control in controls {
            control.frame = NSRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
            x += side + 8
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var mouseDownCanMoveWindow: Bool { false }
}

@MainActor
private final class WindowControl: NSControl {
    enum Kind { case close, minimize, zoom }
    let kind: Kind
    private unowned let owner: WindowButtons
    private var pressed = false

    init(kind: Kind, owner: WindowButtons) {
        self.kind = kind
        self.owner = owner
        super.init(frame: .zero)
        setAccessibilityRole(.button)
        setAccessibilityLabel(kind == .close ? "Close" : kind == .minimize ? "Minimise" : "Zoom")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let active = window?.isKeyWindow ?? false
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        if owner.gnome {
            (pressed ? Look.pressed : (owner.isHovering ? Look.hover : Look.hover.withAlphaComponent(0.5))).setFill()
            circle.fill()
            let name = kind == .close ? "xmark" : kind == .minimize ? "minus" : "plus"
            drawGlyph(name, size: 9, color: Look.fg)
            return
        }
        let colours: [Kind: String] = [.close: "#ff5f57", .minimize: "#febc2e", .zoom: "#28c840"]
        let fill = active || owner.isHovering ? Hex.color(colours[kind]!) : Look.inactiveLight
        (pressed ? fill.blended(withFraction: 0.25, of: .black) ?? fill : fill).setFill()
        circle.fill()
        if owner.isHovering {
            let name = kind == .close ? "xmark" : kind == .minimize ? "minus" : "arrow.up.left.and.arrow.down.right"
            drawGlyph(name, size: kind == .zoom ? 6 : 7, color: NSColor(white: 0, alpha: 0.55))
        }
    }

    private func drawGlyph(_ name: String, size: CGFloat, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .bold).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        let s = image.size
        image.draw(in: NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height))
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true; needsDisplay = true
        guard let window else { return }
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if pressed != inside { pressed = inside; needsDisplay = true }
            if next.type == .leftMouseUp { break }
        }
        let fire = pressed
        pressed = false; needsDisplay = true
        guard fire else { return }
        switch kind {
        case .close: window.performClose(nil)
        case .minimize: window.performMiniaturize(nil)
        case .zoom:
            if owner.gnome || event.modifierFlags.contains(.option) { window.performZoom(nil) } else { window.toggleFullScreen(nil) }
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - Tab strip

/// The row of tabs plus the + button. Lays tabs out by hand so titles can never spill out.
@MainActor
final class TabStripView: NSView {
    private(set) var tabViews: [TabView] = []
    let newTabButton = ToolbarButton(symbol: "plus", label: "New Tab (⌘T)")
    private let track = ColorView { Look.field }
    var style: Settings.TabStyle = .pill { didSet { needsLayout = true } }
    var fill = false { didSet { needsLayout = true } }
    /// Connected tabs join the toolbar below them (true) or above them (false).
    var joinsBelow = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(track)
        addSubview(newTabButton)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func setTabs(_ views: [TabView], animated: Bool) {
        for old in tabViews where !views.contains(where: { $0 === old }) { old.removeFromSuperview() }
        for view in views where view.superview !== self { addSubview(view, positioned: .below, relativeTo: newTabButton) }
        tabViews = views
        needsLayout = true
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.allowsImplicitAnimation = true
                layoutSubtreeIfNeeded()
            }
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil); return }
        window?.performDrag(with: event)
    }

    /// Which slot a point along the strip falls in (for drag-to-reorder).
    func index(at x: CGFloat) -> Int {
        guard let first = tabViews.first else { return 0 }
        let step = first.frame.width + spacing
        return max(0, min(tabViews.count - 1, Int((x - first.frame.minX) / max(step, 1))))
    }

    private var spacing: CGFloat { style == .segmented ? 2 : 4 }

    override func layout() {
        let m = Look.metrics
        let h = bounds.height
        let button = m.button
        let count = CGFloat(max(tabViews.count, 1))
        let available = bounds.width - button - 8 - (style == .segmented ? 6 : 0)
        var width = (available - spacing * (count - 1)) / count
        if !fill { width = min(width, 240) }
        width = max(floor(width), 40)

        let tabHeight: CGFloat
        let tabY: CGFloat
        switch style {
        case .pill, .underline:
            tabHeight = min(h - 8, m.field + 2)
            tabY = (h - tabHeight) / 2
        case .connected:
            tabHeight = h - 6
            tabY = joinsBelow ? 6 : 0
        case .segmented:
            tabHeight = min(h - 12, m.field - 2)
            tabY = (h - tabHeight) / 2
        }

        var x: CGFloat = style == .segmented ? 3 : 0
        for (i, tab) in tabViews.enumerated() {
            tab.frame = NSRect(x: x, y: tabY, width: width, height: tabHeight)
            let next = i + 1 < tabViews.count ? tabViews[i + 1] : nil
            tab.showDivider = !(tab.isSelected || (next?.isSelected ?? true))
            x += width + spacing
        }
        let end = tabViews.isEmpty ? x : x - spacing
        track.isHidden = style != .segmented
        if style == .segmented {
            let trackHeight = tabHeight + 6
            track.frame = NSRect(x: 0, y: (h - trackHeight) / 2, width: end + 3, height: trackHeight)
            track.layer?.cornerRadius = m.radius(for: trackHeight)
        }
        newTabButton.frame = NSRect(x: min(end + 6 + (style == .segmented ? 3 : 0), bounds.width - button),
                                    y: (h - button) / 2, width: button, height: button)
    }
}

/// One tab. Its look depends on the Tab style setting.
@MainActor
final class TabView: NSView {
    private weak var browser: Browser?
    private weak var tab: Tab?
    private let icon = NSImageView()
    private let label = makeLabel()
    private let closeButton = HoverButton()
    private(set) var isSelected = false
    private var hovering = false { didSet { needsLayout = true; needsDisplay = true } }
    private var style: Settings.TabStyle = .pill
    private var centerTitle = false
    private var closeOnHover = false
    var showDivider = false { didSet { if showDivider != oldValue { needsDisplay = true } } }
    var joinsBelow = true

    init(browser: Browser, tab: Tab) {
        self.browser = browser
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        icon.imageScaling = .scaleNone
        closeButton.image = Icons.symbol("xmark", pointSize: 9, weight: .semibold)
        closeButton.imageScaling = .scaleNone
        closeButton.cornerRadius = 9
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Close Tab (⌘W)"
        [icon, label, closeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func configure(title: String, icon image: NSImage?, selected: Bool, loaded: Bool, loading: Bool, settings s: Settings) {
        isSelected = selected
        style = s.tabStyle
        centerTitle = s.centerTabs
        closeOnHover = s.closeOnHover
        label.stringValue = title
        label.alignment = centerTitle ? .center : .natural
        label.font = .systemFont(ofSize: 12.5, weight: selected ? .medium : .regular)
        label.textColor = selected ? Look.fg : (loaded ? Look.fgSecondary : Look.fgTertiary)
        toolTip = title
        if loading {
            icon.image = Icons.symbol("circle.dotted", pointSize: 13)
            icon.contentTintColor = Look.accent
        } else if let image {
            icon.image = Icons.fit(image)
            icon.contentTintColor = nil
        } else {
            icon.image = Icons.symbol("globe", pointSize: 13)
            icon.contentTintColor = Look.fgSecondary
        }
        closeButton.contentTintColor = Look.fgSecondary
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        let w = bounds.width, h = bounds.height
        let pad: CGFloat = 10, iconSide = Icons.size, closeSide: CGFloat = 18
        // Too tight for a readable title: show only the icon (or the close button on the active tab).
        let narrow = w < (isSelected ? 96 : 76)
        let showClose = closeOnHover ? hovering : (isSelected || hovering || w >= 150)
        closeButton.isHidden = !showClose || (narrow && !isSelected)
        closeButton.frame = NSRect(x: w - 7 - closeSide, y: (h - closeSide) / 2, width: closeSide, height: closeSide)

        if narrow {
            label.isHidden = true
            icon.isHidden = false
            if closeButton.isHidden || w < iconSide + closeSide + 20 {
                if !closeButton.isHidden && w < iconSide + closeSide + 20 { icon.isHidden = true }
                icon.frame = NSRect(x: (w - iconSide) / 2, y: (h - iconSide) / 2, width: iconSide, height: iconSide)
                closeButton.frame.origin.x = (w - closeSide) / 2
            } else {
                let x0 = (w - iconSide - 6 - closeSide) / 2
                icon.frame = NSRect(x: x0, y: (h - iconSide) / 2, width: iconSide, height: iconSide)
                closeButton.frame.origin.x = x0 + iconSide + 6
            }
            return
        }
        icon.isHidden = false
        label.isHidden = false
        icon.frame = NSRect(x: pad, y: (h - iconSide) / 2, width: iconSide, height: iconSide)
        let left = icon.frame.maxX + 7
        // Space for the close button is always kept, so titles don't jump when it appears.
        let right = (closeOnHover && !hovering) ? w - pad : closeButton.frame.minX - 4
        let lh = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: left, y: floor((h - lh) / 2), width: max(0, right - left), height: lh)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = Look.metrics.radius(for: bounds.height)
        switch style {
        case .pill:
            if isSelected { fill(Look.raised, bounds, r, shadow: true) } else if hovering { fill(Look.hover, bounds, r) }
        case .underline:
            if hovering && !isSelected { fill(Look.hover, bounds, r) }
            if isSelected {
                Look.accent.setFill()
                NSBezierPath(roundedRect: NSRect(x: 10, y: bounds.height - 2.5, width: bounds.width - 20, height: 2.5),
                             xRadius: 1.25, yRadius: 1.25).fill()
            }
        case .connected:
            if isSelected { fillConnected(r) } else if hovering { fill(Look.hover, bounds.insetBy(dx: 2, dy: 3), r) }
        case .segmented:
            if isSelected { fill(Look.raised, bounds, r, shadow: true) } else if hovering { fill(Look.hover, bounds, r) }
        }
        if showDivider && (style == .pill || style == .connected) {
            Look.divider.setFill()
            NSRect(x: bounds.width + 1.5, y: bounds.height * 0.28, width: 1, height: bounds.height * 0.44).fill()
        }
    }

    private func fill(_ color: NSColor, _ rect: NSRect, _ r: CGFloat, shadow: Bool = false) {
        NSGraphicsContext.saveGraphicsState()
        if shadow {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.12)
            s.shadowBlurRadius = 2
            s.shadowOffset = NSSize(width: 0, height: -0.5)
            s.set()
        }
        color.setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: shadow ? 1 : 0, dy: shadow ? 1 : 0), xRadius: r, yRadius: r).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Selected tab in Connected style: rounded on the side away from the toolbar, flat where it joins.
    private func fillConnected(_ r: CGFloat) {
        let b = bounds
        let path = NSBezierPath()
        if joinsBelow {
            path.move(to: NSPoint(x: b.minX, y: b.maxY))
            path.line(to: NSPoint(x: b.minX, y: b.minY + r))
            path.appendArc(withCenter: NSPoint(x: b.minX + r, y: b.minY + r), radius: r, startAngle: 180, endAngle: 270)
            path.line(to: NSPoint(x: b.maxX - r, y: b.minY))
            path.appendArc(withCenter: NSPoint(x: b.maxX - r, y: b.minY + r), radius: r, startAngle: 270, endAngle: 360)
            path.line(to: NSPoint(x: b.maxX, y: b.maxY))
        } else {
            path.move(to: NSPoint(x: b.minX, y: b.minY))
            path.line(to: NSPoint(x: b.minX, y: b.maxY - r))
            path.appendArc(withCenter: NSPoint(x: b.minX + r, y: b.maxY - r), radius: r, startAngle: 180, endAngle: 90, clockwise: true)
            path.line(to: NSPoint(x: b.maxX - r, y: b.maxY))
            path.appendArc(withCenter: NSPoint(x: b.maxX - r, y: b.maxY - r), radius: r, startAngle: 90, endAngle: 0, clockwise: true)
            path.line(to: NSPoint(x: b.maxX, y: b.minY))
        }
        path.close()
        Look.raised.setFill()
        path.fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let browser, let tab, let window else { return }
        if event.clickCount == 1 { browser.select(tab) }
        // Drag sideways to reorder; follow the mouse until it's released.
        let start = event.locationInWindow
        var dragging = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            if !dragging, abs(next.locationInWindow.x - start.x) < 6 { continue }
            dragging = true
            guard let strip = superview as? TabStripView else { continue }
            browser.moveTab(tab, to: strip.index(at: strip.convert(next.locationInWindow, from: nil).x))
        }
    }

    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { closeClicked() } }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let browser, let tab else { return nil }
        return browser.tabMenu(for: tab)
    }

    @objc private func closeClicked() {
        if let browser, let tab { browser.close(tab) }
    }
}

// MARK: - Address bar

final class AddressField: NSTextField {
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus?() }
        return ok
    }
}

/// The address field: a security icon, the address, and the bookmark star.
/// Shows a short address (domain in full colour) until you click it.
@MainActor
final class AddressBar: NSView {
    let field = AddressField()
    let star = ToolbarButton(symbol: "star", label: "Bookmark This Page (⌘D)")
    private let status = NSImageView()
    private(set) var focused = false
    private var hovering = false { didSet { needsDisplay = true } }
    var centered = false { didSet { if !focused { showShort() } } }
    var url: URL? { didSet { if !focused { showShort() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.onFocus = { [weak self] in self?.setFocused(true) }
        status.imageScaling = .scaleNone
        star.cornerRadius = 7
        [status, field, star].forEach(addSubview)
        showShort()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        let h = bounds.height, w = bounds.width
        let starSide = h - 8
        star.frame = NSRect(x: w - 4 - starSide, y: 4, width: starSide, height: starSide)
        status.frame = NSRect(x: 11, y: (h - Icons.size) / 2, width: Icons.size, height: Icons.size)
        let fh = ceil(field.intrinsicContentSize.height)
        let left = status.frame.maxX + 8
        let right = (star.isHidden ? w - 12 : star.frame.minX - 4)
        field.frame = NSRect(x: left, y: floor((h - fh) / 2), width: max(0, right - left), height: fh)
    }

    func setFocused(_ on: Bool) {
        guard on != focused else { return }
        focused = on
        if on {
            field.alignment = .natural
            field.textColor = Look.fg
            field.stringValue = url?.absoluteString ?? ""
            // Select everything once the field editor is ready, like Chrome and Firefox.
            DispatchQueue.main.async { [weak self] in self?.field.currentEditor()?.selectAll(nil) }
            status.image = Icons.symbol("magnifyingglass", pointSize: 13)
            status.contentTintColor = Look.fgSecondary
        } else {
            showShort()
        }
        needsDisplay = true
    }

    func restyle() {
        field.placeholderAttributedString = NSAttributedString(string: "Search or type a URL", attributes: [
            .foregroundColor: Look.fgSecondary, .font: NSFont.systemFont(ofSize: 13)])
        star.contentTintColor = star.contentTintColor   // keeps an accent tint
        if !focused { showShort() }
        needsDisplay = true
        needsLayout = true
    }

    private func showShort() {
        field.alignment = centered ? .center : .natural
        if let url {
            let (domain, rest) = Self.split(url)
            let text = NSMutableAttributedString(string: domain, attributes: [.foregroundColor: Look.fg, .font: NSFont.systemFont(ofSize: 13)])
            text.append(NSAttributedString(string: rest, attributes: [.foregroundColor: Look.fgSecondary, .font: NSFont.systemFont(ofSize: 13)]))
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = centered ? .center : .natural
            paragraph.lineBreakMode = .byTruncatingTail
            text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
            field.attributedStringValue = text
        } else {
            field.stringValue = ""
        }
        switch url?.scheme {
        case "https": status.image = Icons.symbol("lock", pointSize: 12, weight: .medium); status.toolTip = "Connection is secure"
        case "http": status.image = Icons.symbol("exclamationmark.triangle", pointSize: 12); status.toolTip = "Connection is not secure"
        case nil: status.image = Icons.symbol("magnifyingglass", pointSize: 13); status.toolTip = nil
        default: status.image = Icons.symbol("doc", pointSize: 12); status.toolTip = nil
        }
        status.contentTintColor = url?.scheme == "http" ? .systemOrange : Look.fgSecondary
    }

    /// "en.wikipedia.org" and "/wiki/Pebble", without https:// or www.
    static func split(_ url: URL) -> (String, String) {
        guard let scheme = url.scheme, scheme == "http" || scheme == "https", var host = url.host() else {
            return (url.absoluteString, "")
        }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if let port = url.port { host += ":\(port)" }
        var rest = url.path() == "/" ? "" : url.path()
        if let query = url.query() { rest += "?" + query }
        return (host, rest.removingPercentEncoding ?? rest)
    }

    static func short(_ url: URL) -> String { let (a, b) = split(url); return a + b }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = Look.metrics.radius(for: bounds.height)
        layer?.backgroundColor = (focused ? Look.raised : (hovering ? Look.fieldHover : Look.field)).cgColor
        layer?.borderWidth = focused ? 1.5 : 0
        layer?.borderColor = Look.accent.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
    override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - Bookmarks bar

/// Bookmarks bar. Bookmarks that don't fit go in the » menu at the end.
@MainActor
final class BookmarksBar: NSView {
    var open: ((URL, Bool) -> Void)?
    private var buttons: [BookmarkButton] = []
    private let overflow = ToolbarButton(symbol: "chevron.right.2", label: "More Bookmarks")

    override init(frame: NSRect) {
        super.init(frame: frame)
        overflow.target = self
        overflow.action = #selector(showOverflow)
        addSubview(overflow)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    var isEmpty: Bool { Bookmarks.shared.items.isEmpty }

    func reload() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = Bookmarks.shared.items.compactMap { bookmark in
            guard let url = URL(string: bookmark.url) else { return nil }
            let button = BookmarkButton(title: bookmark.title, url: url)
            button.open = { [weak self] newTab in self?.open?(url, newTab) }
            addSubview(button)
            return button
        }
        needsLayout = true
    }

    override func layout() {
        let h = bounds.height
        let side = Look.metrics.button - 4
        let limit = bounds.width - side - 8
        var x: CGFloat = 0
        var hiddenAny = false
        for button in buttons {
            let w = min(button.intrinsicContentSize.width, 180)
            if x + w > limit { button.isHidden = true; hiddenAny = true; continue }
            button.isHidden = false
            button.frame = NSRect(x: x, y: (h - 24) / 2, width: w, height: 24)
            x += w + 2
        }
        overflow.isHidden = !hiddenAny
        overflow.frame = NSRect(x: bounds.width - side, y: (h - side) / 2, width: side, height: side)
    }

    @objc private func showOverflow() {
        let menu = NSMenu()
        for bookmark in Bookmarks.shared.items {
            guard let url = URL(string: bookmark.url) else { continue }
            menu.addItem(ClosureMenuItem(title: bookmark.title, image: Icons.fit(Favicons.cached(for: url)) ?? Icons.symbol("globe")) {
                [weak self] in self?.open?(url, false)
            })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: overflow.bounds.height + 4), in: overflow)
    }
}

@MainActor
private final class BookmarkButton: HoverButton {
    var open: ((Bool) -> Void)?
    private let url: URL

    init(title: String, url: URL) {
        self.url = url
        super.init(frame: .zero)
        self.title = title
        image = Icons.fit(Favicons.cached(for: url)) ?? Icons.symbol("globe", pointSize: 13)
        imagePosition = .imageLeading
        imageScaling = .scaleNone
        font = .systemFont(ofSize: 12)
        lineBreakMode = .byTruncatingTail
        (cell as? NSButtonCell)?.truncatesLastVisibleLine = true
        attributedTitle = NSAttributedString(string: " " + title, attributes: [.foregroundColor: Look.fg, .font: NSFont.systemFont(ofSize: 12)])
        toolTip = url.absoluteString
        target = self
        action = #selector(clicked)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += 16
        return size
    }

    @objc private func clicked() { open?(NSEvent.modifierFlags.contains(.command)) }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { open?(true) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Open") { [weak self] in self?.open?(false) })
        menu.addItem(ClosureMenuItem(title: "Open in New Tab") { [weak self] in self?.open?(true) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Delete") { [url] in
            Bookmarks.shared.items.removeAll { $0.url == url.absoluteString }
        })
        return menu
    }
}

// MARK: - Extensions

/// A pinned extension's toolbar button: its icon at the shared 16pt size, plus its badge.
@MainActor
final class ExtensionButton: HoverButton {
    let context: WKWebExtensionContext
    private let badge = makeLabel(size: 8, weight: .bold)

    init(context: WKWebExtensionContext, target: AnyObject, action: Selector) {
        self.context = context
        super.init(frame: .zero)
        self.target = target
        self.action = action
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        toolTip = context.webExtension.displayName
        badge.textColor = .white
        badge.drawsBackground = true
        badge.backgroundColor = .systemGray
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 4
        badge.layer?.masksToBounds = true
        badge.isHidden = true
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: Look.metrics.button, height: Look.metrics.button) }

    override func layout() {
        super.layout()
        let w = min(max(badge.intrinsicContentSize.width + 4, 12), bounds.width)
        badge.frame = NSRect(x: bounds.width - w, y: 1, width: w, height: 11)
    }

    static func icon(for context: WKWebExtensionContext, tab: Tab?) -> NSImage {
        let size = NSSize(width: 32, height: 32)   // ask for 2x, then fit to 16pt
        let source = context.action(for: tab)?.icon(for: size)
            ?? context.webExtension.actionIcon(for: size) ?? context.webExtension.icon(for: size)
        return Icons.fit(source) ?? Icons.symbol("puzzlepiece.extension")
    }

    func refresh(for tab: Tab?) {
        let action = context.action(for: tab)
        image = Self.icon(for: context, tab: tab)
        let text = action?.badgeText ?? ""
        badge.stringValue = text
        badge.isHidden = text.isEmpty
        if let label = action?.label, !label.isEmpty { toolTip = label }
        alphaValue = (action?.isEnabled ?? true) ? 1 : 0.5
        needsLayout = true
    }
}

// MARK: - Page card

/// Holds the page. With "Page fills the window" off it's a rounded card inset from the edges, like Pebble.
@MainActor
final class CardView: NSView {
    let progress = ProgressLine()
    private(set) var page: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(progress)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ view: NSView) {
        if page === view { return }
        page?.removeFromSuperview()
        page = view
        view.autoresizingMask = [.width, .height]
        view.frame = bounds
        addSubview(view, positioned: .below, relativeTo: progress)
    }

    var flush = false { didSet { needsDisplay = true } }

    override func layout() {
        page?.frame = bounds
        progress.frame = NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = flush ? 0 : Look.metrics.radius
        layer?.backgroundColor = Look.raised.cgColor
        layer?.borderWidth = flush ? 0 : 0.5
        layer?.borderColor = Look.divider.cgColor
    }
}

/// Thin loading bar along the top of the page, in the accent colour.
final class ProgressLine: NSView {
    private var value: Double = 0

    func set(_ value: Double, loading: Bool) {
        self.value = value
        isHidden = !loading || value >= 1
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Look.accent.setFill()
        NSRect(x: 0, y: 0, width: bounds.width * value, height: bounds.height).fill()
    }
}

// MARK: - New tab page

/// The new-tab page: a search box and shortcuts to your most visited sites.
/// Native, so an empty tab costs no page process.
@MainActor
final class NewTabView: NSView {
    var onSearch: (() -> Void)?
    private var open: ((URL) -> Void)?
    private let search = SearchPill()
    private var tiles: [ShortcutTile] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        search.onClick = { [weak self] in self?.onSearch?() }
        addSubview(search)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func reload(open: @escaping (URL) -> Void) {
        self.open = open
        search.text = "Search \(SettingsStore.shared.settings.searchEngineName) or type a URL"
        tiles.forEach { $0.removeFromSuperview() }
        tiles = History.shared.topSites(limit: 8).compactMap { site in
            guard let url = URL(string: site.url) else { return nil }
            var host = url.host() ?? site.url
            if host.hasPrefix("www.") { host.removeFirst(4) }
            let tile = ShortcutTile(title: site.title.isEmpty ? host : site.title, url: url)
            tile.onClick = { [weak self] in self?.open?(url) }
            addSubview(tile)
            return tile
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        let w = bounds.width
        let searchWidth = min(580, w - 48)
        let top = max(48, bounds.height * 0.22)
        search.frame = NSRect(x: (w - searchWidth) / 2, y: top, width: searchWidth, height: 48)
        let tileW: CGFloat = 104, tileH: CGFloat = 100, gap: CGFloat = 12
        let perRow = max(1, min(4, Int((w - 48 + gap) / (tileW + gap))))
        for (i, tile) in tiles.enumerated() {
            let row = i / perRow, col = i % perRow
            let inRow = min(perRow, tiles.count - row * perRow)
            let rowWidth = CGFloat(inRow) * tileW + CGFloat(inRow - 1) * gap
            tile.frame = NSRect(x: (w - rowWidth) / 2 + CGFloat(col) * (tileW + gap),
                                y: search.frame.maxY + 40 + CGFloat(row) * (tileH + gap), width: tileW, height: tileH)
        }
    }
}

@MainActor
private final class SearchPill: NSView {
    var onClick: (() -> Void)?
    var text = "" { didSet { label.stringValue = text } }
    private let icon = NSImageView()
    private let label = makeLabel(size: 15)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        icon.image = Icons.symbol("magnifyingglass", pointSize: 15)
        icon.imageScaling = .scaleNone
        [icon, label].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func layout() {
        let h = bounds.height
        icon.frame = NSRect(x: 18, y: (h - 20) / 2, width: 20, height: 20)
        let lh = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 48, y: floor((h - lh) / 2), width: bounds.width - 64, height: lh)
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = Look.metrics.radius(for: bounds.height)
        layer?.backgroundColor = Look.field.cgColor
        icon.contentTintColor = Look.fgSecondary
        label.textColor = Look.fgSecondary
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
}

@MainActor
private final class ShortcutTile: HoverButton {
    var onClick: (() -> Void)?
    private let circle = ColorView { Look.field }
    private let icon = NSImageView()
    private let label = makeLabel(size: 12)

    init(title: String, url: URL) {
        super.init(frame: .zero)
        toolTip = url.absoluteString
        target = self
        action = #selector(clicked)
        icon.image = Icons.fit(Favicons.cached(for: url), side: 24) ?? Icons.symbol("globe", pointSize: 18)
        icon.imageScaling = .scaleNone
        icon.contentTintColor = Look.fgSecondary
        label.stringValue = title
        label.alignment = .center
        label.textColor = Look.fg
        [circle, icon, label].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func layout() {
        let w = bounds.width
        circle.frame = NSRect(x: (w - 52) / 2, y: 12, width: 52, height: 52)
        circle.layer?.cornerRadius = 26
        icon.frame = NSRect(x: (w - 24) / 2, y: 26, width: 24, height: 24)
        let lh = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 6, y: 74, width: w - 12, height: lh)
    }
    @objc private func clicked() { onClick?() }
}
