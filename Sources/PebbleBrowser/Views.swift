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
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) {
            [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.minimizeAfterFullScreen, (note.object as? NSWindow) === self.window else { return }
                self.minimizeAfterFullScreen = false
                self.window?.miniaturize(nil)
            }
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controls.forEach { $0.needsDisplay = true } }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Set when Minimise is clicked in full screen; the window minimises once it has left full screen.
    var minimizeAfterFullScreen = false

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
        case .minimize:
            // macOS can't minimise a full-screen window: leave full screen first, then minimise.
            if window.styleMask.contains(.fullScreen) {
                owner.minimizeAfterFullScreen = true
                window.toggleFullScreen(nil)
            } else {
                window.performMiniaturize(nil)
            }
        case .zoom:
            if window.styleMask.contains(.fullScreen) || !(owner.gnome || event.modifierFlags.contains(.option)) {
                window.toggleFullScreen(nil)
            } else {
                window.performZoom(nil)
            }
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - Tab strip

/// The tabs plus the + button, along the top or down the side. Lays tabs out by hand so titles can
/// never spill out, and slides them when tabs open, close or move.
@MainActor
final class TabStripView: NSView {
    private(set) var tabViews: [TabView] = []
    /// Every tab on screen in order, including ones still sliding shut.
    private var order: [TabView] = []
    let newTabButton = ToolbarButton(symbol: "plus", label: "New Tab (⌘T)")
    private let track = ColorView { Look.field }
    var style: Settings.TabStyle = .pill { didSet { needsLayout = true } }
    var fill = false { didSet { needsLayout = true } }
    /// Tabs run down the side of the window instead of along the top.
    var vertical = false {
        didSet {
            guard vertical != oldValue else { return }
            clip.vertical = vertical
            scrollOffset = 0
            frozenWidth = nil
            revealedTab = nil
            needsLayout = true
        }
    }
    /// Connected tabs join the toolbar below them (true) or above them (false).
    var joinsBelow = true
    /// One divider per gap between tabs. Ones touching a hovered tab fade out.
    private var dividers: [ColorView] = []
    /// Set while closing tabs with the mouse; cleared when the mouse leaves the strip.
    private var frozenWidth: CGFloat?
    /// Holds the tabs and clips them, so overflowing tabs scroll instead of running off the window.
    private let clip = TabClipView()
    /// How far the tabs are scrolled when they don't all fit.
    private var scrollOffset: CGFloat = 0
    private weak var revealedTab: TabView?
    /// Where each tab in `tabViews` sits once any slide has finished.
    private var restingFrames: [NSRect] = []
    /// Narrowest an unpinned tab gets before the strip starts scrolling: room for the icon and a few letters.
    static let minTabWidth: CGFloat = 88
    static let maxTabWidth: CGFloat = 240
    private static let pinnedWidth: CGFloat = 44

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(clip)
        clip.addSubview(track)
        addSubview(newTabButton)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func freezeWidths() {
        guard !vertical, let i = tabViews.firstIndex(where: { !$0.isPinned }), i < restingFrames.count else { return }
        frozenWidth = restingFrames[i].width
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    override func mouseExited(with event: NSEvent) {
        guard frozenWidth != nil else { return }
        frozenWidth = nil
        slideFrom = Dictionary(uniqueKeysWithValues: order.map { (ObjectIdentifier($0), $0.frame) })
        startSlide()
    }

    /// Wheel or trackpad scrolling moves along the tabs when they overflow.
    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        let step = event.hasPreciseScrollingDeltas ? delta : delta * 12
        guard step != 0 else { return }
        scrollOffset -= step
        needsLayout = true
    }

    // MARK: Sliding

    /// Where each tab was when the current slide began. nil = nothing is sliding.
    private var slideFrom: [ObjectIdentifier: NSRect]?
    private var slideProgress: CGFloat = 1
    private var slideClock: CFTimeInterval?
    private var slideLink: CADisplayLink?
    static let slideDuration: CFTimeInterval = 0.2
    var isSliding: Bool { slideFrom != nil }

    func setTabs(_ views: [TabView], animated: Bool) {
        guard !tabViews.elementsEqual(views, by: ===) else { needsLayout = true; return }
        let staying = Set(views.map(ObjectIdentifier.init))
        let known = Set(order.map(ObjectIdentifier.init))
        let canSlide = animated && window != nil && !restingFrames.isEmpty
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && tabViews.contains { staying.contains(ObjectIdentifier($0)) }
        guard canSlide else {
            order.filter { !staying.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
            for view in views where view.superview !== clip { clip.addSubview(view) }
            tabViews = views
            order = views
            endSlide()
            needsLayout = true
            return
        }

        var from = Dictionary(uniqueKeysWithValues: order.map { (ObjectIdentifier($0), $0.frame) })
        // Closed tabs keep their place in the row while they slide shut.
        var next = views
        for (i, view) in order.enumerated() where !staying.contains(ObjectIdentifier(view)) {
            let at = i == 0 ? 0 : (next.firstIndex { $0 === order[i - 1] }.map { $0 + 1 } ?? 0)
            next.insert(view, at: at)
            if view.phase != .closing {
                view.phase = .closing
                view.contentSize = view.contentSize ?? view.frame.size
            }
        }
        // New tabs start with no width at the end of the tab before them.
        for (i, view) in next.enumerated() where !known.contains(ObjectIdentifier(view)) {
            let before = i > 0 ? from[ObjectIdentifier(next[i - 1])] : nil
            let like = before ?? next.dropFirst(i + 1).lazy.compactMap { from[ObjectIdentifier($0)] }.first ?? .zero
            var start = like
            if vertical {
                start.origin = NSPoint(x: 0, y: before.map { $0.maxY + spacing } ?? like.minY)
                start.size = NSSize(width: clip.bounds.width, height: 0)
            } else {
                start.origin.x = before.map { $0.maxX + spacing } ?? like.minX
                start.size.width = 0
            }
            from[ObjectIdentifier(view)] = start
            view.phase = .opening
            view.frame = start
            clip.addSubview(view)
        }
        tabViews = views
        order = next
        slideFrom = from
        startSlide()
    }

    private func startSlide() {
        slideProgress = 0
        slideClock = nil
        if slideLink == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            slideLink = link
        }
        needsLayout = true
    }

    @objc private func tick(_ link: CADisplayLink) {
        // The clock starts at the first frame, so time spent loading a page doesn't eat the slide.
        let start = slideClock ?? link.timestamp
        slideClock = start
        advanceSlide(to: (link.timestamp - start) / Self.slideDuration)
    }

    /// Moves the slide to `t` (0 = start, 1 = done).
    func advanceSlide(to t: Double) {
        guard isSliding else { return }
        slideProgress = CGFloat(1 - pow(1 - min(max(t, 0), 1), 3))
        if t >= 1 { endSlide() }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if !isSliding { tabViews.forEach { $0.syncHover() } }
    }

    private func endSlide() {
        slideLink?.invalidate()
        slideLink = nil
        slideFrom = nil
        slideProgress = 1
        order.filter { $0.phase == .closing }.forEach { $0.removeFromSuperview() }
        order = tabViews
        for view in tabViews { view.phase = .open; view.contentSize = nil }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endSlide() }
    }

    // MARK: Mouse

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil); return }
        window?.performDrag(with: event)
    }

    /// Which slot a point in the strip falls in (for drag-to-reorder).
    func index(at point: NSPoint) -> Int {
        guard !restingFrames.isEmpty else { return 0 }
        let p = NSPoint(x: point.x - clip.frame.minX, y: point.y - clip.frame.minY)
        let i = restingFrames.indices.first { i in
            let f = restingFrames[i]
            guard vertical else { return p.x < f.maxX + spacing / 2 }
            return p.y < f.maxY + spacing / 2 && (!tabViews[i].isPinned || p.x < f.maxX + spacing / 2)
        }
        return i ?? tabViews.count - 1
    }

    // MARK: Layout

    private func layoutDividers() {
        let gaps = max(0, tabViews.count - 1)
        while dividers.count < gaps {
            let d = ColorView { Look.tabDivider }
            clip.addSubview(d)
            dividers.append(d)
        }
        while dividers.count > gaps { dividers.removeLast().removeFromSuperview() }
        for (i, d) in dividers.enumerated() {
            let next = tabViews[i + 1].frame
            if vertical {
                d.frame = NSRect(x: 10, y: next.minY - (spacing + 1) / 2, width: max(0, clip.bounds.width - 20), height: 1)
            } else {
                let h = (next.height * 0.55).rounded()
                d.frame = NSRect(x: next.minX - (spacing + 1) / 2, y: next.minY + (next.height - h) / 2, width: 1, height: h)
            }
        }
        updateDividers(animated: false)
    }

    /// Hides dividers next to the tab under the mouse. Connected and Segmented tabs have a filled
    /// shape that already marks the selected tab's edges, so theirs hide beside it too.
    func updateDividers(animated: Bool = true) {
        let hideBySelected = style == .connected || style == .segmented
        for (i, d) in dividers.enumerated() where i + 1 < tabViews.count {
            let a = tabViews[i], b = tabViews[i + 1]
            let hidden = a.isHovering || b.isHovering || (hideBySelected && (a.isSelected || b.isSelected))
                || (vertical && b.isPinned)
            // Lines across a whole row read stronger than the short ones between top tabs.
            let alpha: CGFloat = hidden ? 0 : (vertical ? 0.6 : 1)
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.15
                    d.animator().alphaValue = alpha
                }
            } else {
                d.alphaValue = alpha
            }
        }
    }

    private var spacing: CGFloat { style == .segmented ? 2 : 4 }

    /// Tab frames before scrolling, for tabs along the top.
    private func rowFrames(area: CGFloat) -> [NSRect] {
        let m = Look.metrics, h = bounds.height
        let pinnedCount = tabViews.filter(\.isPinned).count
        let pinnedSpace = CGFloat(pinnedCount) * (Self.pinnedWidth + spacing)
        let count = CGFloat(max(tabViews.count - pinnedCount, 1))
        let available = area - (style == .segmented ? 6 : 0) - pinnedSpace
        var width = (available - spacing * (count - 1)) / count
        if !fill { width = min(width, Self.maxTabWidth) }
        width = max(floor(width), Self.minTabWidth)
        if let frozenWidth { width = min(width, frozenWidth) }

        let tabHeight: CGFloat, tabY: CGFloat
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
        return tabViews.map { tab in
            let w = tab.isPinned ? Self.pinnedWidth : width
            defer { x += w + spacing }
            return NSRect(x: x, y: tabY, width: w, height: tabHeight)
        }
    }

    /// Tab frames before scrolling, for tabs down the side: a grid of pinned icons, then one tab per row.
    private func columnFrames() -> [NSRect] {
        let inset: CGFloat = style == .segmented ? 3 : 0
        let width = max(0, bounds.width - inset * 2)
        let h = Look.metrics.field + 2
        let perRow = max(1, Int((width + spacing) / (Self.pinnedWidth + spacing)))
        let pinnedCount = tabViews.filter(\.isPinned).count
        let pinnedRows = (pinnedCount + perRow - 1) / perRow
        return tabViews.indices.map { i in
            if i < pinnedCount {
                return NSRect(x: inset + CGFloat(i % perRow) * (Self.pinnedWidth + spacing),
                              y: inset + CGFloat(i / perRow) * (h + spacing), width: Self.pinnedWidth, height: h)
            }
            return NSRect(x: inset, y: inset + CGFloat(pinnedRows + i - pinnedCount) * (h + spacing), width: width, height: h)
        }
    }

    override func layout() {
        let m = Look.metrics
        let button = m.button
        let inset: CGFloat = style == .segmented ? 3 : 0
        // The + button is pinned to the end of the strip, so it never moves as tabs open and close.
        let area = max(0, (vertical ? bounds.height : bounds.width) - button - 8)
        if vertical {
            clip.frame = NSRect(x: 0, y: 0, width: bounds.width, height: area)
            newTabButton.frame = NSRect(x: 0, y: bounds.height - button, width: button, height: button)
        } else {
            clip.frame = NSRect(x: 0, y: 0, width: area, height: bounds.height)
            newTabButton.frame = NSRect(x: bounds.width - button, y: (bounds.height - button) / 2, width: button, height: button)
        }

        // Natural positions first, then scroll so they fit the visible area.
        let natural = vertical ? columnFrames() : rowFrames(area: area)
        func start(_ r: NSRect) -> CGFloat { vertical ? r.minY : r.minX }
        func end(_ r: NSRect) -> CGFloat { vertical ? r.maxY : r.maxX }
        let maxOffset = max(0, (natural.last.map(end) ?? 0) + inset - area)
        // When the selected tab changes, scroll it into view.
        if area > 0, let selected = tabViews.firstIndex(where: \.isSelected), tabViews[selected] !== revealedTab {
            revealedTab = tabViews[selected]
            let f = natural[selected]
            if start(f) < scrollOffset { scrollOffset = start(f) - 8 }
            if end(f) > scrollOffset + area { scrollOffset = end(f) - area + 8 }
        }
        scrollOffset = min(max(scrollOffset, 0), maxOffset)
        clip.fadeStart = scrollOffset > 0.5
        clip.fadeEnd = scrollOffset < maxOffset - 0.5
        restingFrames = natural.map { $0.offsetBy(dx: vertical ? 0 : -scrollOffset, dy: vertical ? -scrollOffset : 0) }

        if let slideFrom {
            layoutSlide(from: slideFrom)
        } else {
            for (tab, f) in zip(tabViews, restingFrames) { tab.frame = f }
        }

        track.isHidden = style != .segmented || tabViews.isEmpty
        if !track.isHidden {
            let last = order.map(\.frame).map(end).max() ?? 0
            let first = restingFrames[0]
            track.frame = vertical
                ? NSRect(x: 0, y: -scrollOffset, width: bounds.width, height: last + scrollOffset + 3)
                : NSRect(x: -scrollOffset, y: first.minY - 3, width: last + scrollOffset + 3, height: first.height + 6)
            track.layer?.cornerRadius = m.radius(for: first.height + 6)
        }
        layoutDividers()
    }

    /// Places every tab part-way between where it was and where it's going.
    private func layoutSlide(from: [ObjectIdentifier: NSRect]) {
        let resting = Dictionary(uniqueKeysWithValues: zip(tabViews.map(ObjectIdentifier.init), restingFrames))
        let p = slideProgress
        // Tabs that are closing shrink to nothing at the end of the last tab that's staying.
        var edge: CGFloat = (style == .segmented ? 3 : 0) - scrollOffset
        for view in order {
            let id = ObjectIdentifier(view)
            let a = from[id] ?? resting[id] ?? view.frame
            var b = a
            if let target = resting[id] {
                b = target
                edge = (vertical ? target.maxY : target.maxX) + spacing
                if view.phase == .opening { view.contentSize = target.size }
            } else if vertical {
                b.origin.y = edge
                b.size.height = 0
            } else {
                b.origin.x = edge
                b.size.width = 0
            }
            func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { ((x + (y - x) * p) * 2).rounded() / 2 }
            let minX = mix(a.minX, b.minX), minY = mix(a.minY, b.minY)
            view.frame = NSRect(x: minX, y: minY, width: max(0, mix(a.maxX, b.maxX) - minX),
                                height: max(0, mix(a.maxY, b.maxY) - minY))
        }
    }
}

/// One tab. Its look depends on the Tab style setting.
@MainActor
final class TabView: NSView {
    enum Audio { case none, playing, muted }
    private weak var browser: Browser?
    private weak var tab: Tab?
    private let icon = NSImageView()
    private let spinner = SpinnerView()
    private let audioButton = HoverButton()
    private var audio: Audio = .none
    private var loading = false
    private let label = makeLabel()
    private let closeButton = HoverButton()
    private(set) var isSelected = false
    private var hovering = false {
        didSet {
            needsLayout = true
            needsDisplay = true
            (superview?.superview as? TabStripView)?.updateDividers()
        }
    }
    var isHovering: Bool { hovering }
    private var style: Settings.TabStyle = .pill
    private var centerTitle = false
    private var closeOnHover = false
    var joinsBelow = true
    private var vertical = false
    private var showIcon = true
    enum Phase { case opening, open, closing }
    /// Whether the strip is sliding this tab open or shut.
    var phase: Phase = .open
    /// While sliding open or shut, the contents keep this size and the tab's edge clips them.
    var contentSize: NSSize? { didSet { if contentSize != oldValue { needsLayout = true } } }

    init(browser: Browser, tab: Tab) {
        self.browser = browser
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = true
        icon.imageScaling = .scaleNone
        closeButton.image = Icons.symbol("xmark", pointSize: 9, weight: .semibold)
        closeButton.imageScaling = .scaleNone
        closeButton.cornerRadius = 9
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Close Tab (⌘W)"
        audioButton.imageScaling = .scaleNone
        audioButton.cornerRadius = 9
        audioButton.target = self
        audioButton.action = #selector(audioClicked)
        [icon, spinner, label, audioButton, closeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private(set) var isPinned = false

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { needsDisplay = true }
        super.setFrameSize(size)
    }

    /// A tab sliding shut no longer takes clicks.
    override func hitTest(_ point: NSPoint) -> NSView? { phase == .closing ? nil : super.hitTest(point) }

    /// Tabs can slide under a still mouse, which sends no enter or exit events.
    func syncHover() {
        guard let window, NSApp.isActive else { return }
        let over = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        if over != hovering { hovering = over }
    }

    func configure(title: String, icon image: NSImage?, selected: Bool, loaded: Bool, loading: Bool, audio: Audio,
                   pinned: Bool, settings s: Settings) {
        isPinned = pinned
        self.loading = loading
        self.audio = audio
        spinner.isAnimating = loading
        switch audio {
        case .none: break
        case .playing:
            audioButton.image = Icons.symbol("speaker.wave.2.fill", pointSize: 10)
            audioButton.toolTip = "Mute Tab"
        case .muted:
            audioButton.image = Icons.symbol("speaker.slash.fill", pointSize: 10)
            audioButton.toolTip = "Unmute Tab"
        }
        audioButton.contentTintColor = audio == .muted ? Look.fgSecondary : Look.accent
        isSelected = selected
        style = s.tabStyle
        centerTitle = s.centerTabs
        closeOnHover = s.closeOnHover
        vertical = s.verticalTabs
        showIcon = s.showFavicons || pinned
        label.stringValue = title
        label.alignment = centerTitle ? .center : .natural
        label.font = .systemFont(ofSize: 12.5, weight: selected ? .semibold : .regular)
        label.textColor = selected ? Look.fg : (loaded ? Look.fgTab : Look.fgSecondary)
        toolTip = title
        if let image {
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
        let size = contentSize ?? bounds.size
        let w = size.width, h = size.height
        let pad: CGFloat = 10, iconSide = Icons.size, closeSide: CGFloat = 18
        // Too tight for a readable title: show only the icon (or the close button on the active tab).
        let narrow = isPinned || (showIcon && w < (isSelected ? 96 : 76))
        let showClose = closeOnHover ? hovering : (isSelected || hovering || w >= 150)
        closeButton.isHidden = !showClose || (narrow && !isSelected) || isPinned
        closeButton.frame = NSRect(x: w - 7 - closeSide, y: (h - closeSide) / 2, width: closeSide, height: closeSide)

        audioButton.isHidden = audio == .none || narrow
        spinner.isHidden = true
        defer {
            // While loading, a spinner takes the icon's place.
            spinner.frame = icon.frame
            spinner.isHidden = !loading || icon.isHidden
            if loading { icon.isHidden = true }
        }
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
        icon.isHidden = !showIcon
        label.isHidden = false
        icon.frame = NSRect(x: pad, y: (h - iconSide) / 2, width: iconSide, height: iconSide)
        let left = showIcon ? icon.frame.maxX + 7 : pad
        // Space for the close button is always kept, so titles don't jump when it appears.
        var right = (closeOnHover && !hovering) ? w - pad : closeButton.frame.minX - 4
        if !audioButton.isHidden {
            audioButton.frame = NSRect(x: right - 18, y: (h - 18) / 2, width: 18, height: 18)
            right = audioButton.frame.minX - 3
        }
        let lh = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: left, y: floor((h - lh) / 2), width: max(0, right - left), height: lh)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 3, bounds.height > 3 else { return }
        let r = min(Look.metrics.radius(for: bounds.height), bounds.width / 2)
        switch style {
        case .pill:
            if isSelected { fill(Look.raised, bounds, r, shadow: true) } else if hovering { fill(Look.hover, bounds, r) }
        case .underline:
            if hovering && !isSelected { fill(Look.hover, bounds, r) }
            if isSelected {
                Look.accent.setFill()
                let line = vertical && !isPinned
                    ? NSRect(x: 0, y: 6, width: 2.5, height: max(0, bounds.height - 12))
                    : NSRect(x: 10, y: bounds.height - 2.5, width: max(0, bounds.width - 20), height: 2.5)
                NSBezierPath(roundedRect: line, xRadius: 1.25, yRadius: 1.25).fill()
            }
        case .connected:
            if isSelected && vertical && isPinned { fill(Look.raised, bounds, r) } else if isSelected { fillConnected(r) } else if hovering { fill(Look.hover, bounds.insetBy(dx: 2, dy: 3), r) }
        case .segmented:
            if isSelected { fill(Look.raised, bounds, r, shadow: true) } else if hovering { fill(Look.hover, bounds, r) }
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
        if vertical {
            // Rounded on the left, flat where it meets the page.
            path.move(to: NSPoint(x: b.maxX, y: b.minY))
            path.line(to: NSPoint(x: b.minX + r, y: b.minY))
            path.appendArc(withCenter: NSPoint(x: b.minX + r, y: b.minY + r), radius: r, startAngle: 270, endAngle: 180, clockwise: true)
            path.line(to: NSPoint(x: b.minX, y: b.maxY - r))
            path.appendArc(withCenter: NSPoint(x: b.minX + r, y: b.maxY - r), radius: r, startAngle: 180, endAngle: 90, clockwise: true)
            path.line(to: NSPoint(x: b.maxX, y: b.maxY))
        } else if joinsBelow {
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
        // Drag along the strip to reorder; follow the mouse until it's released.
        let start = event.locationInWindow
        var dragging = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            let moved = max(abs(next.locationInWindow.x - start.x), vertical ? abs(next.locationInWindow.y - start.y) : 0)
            if !dragging, moved < 6 { continue }
            dragging = true
            guard let strip = superview?.superview as? TabStripView else { continue }
            browser.moveTab(tab, to: strip.index(at: strip.convert(next.locationInWindow, from: nil)))
        }
    }

    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { closeClicked() } }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let browser, let tab else { return nil }
        return browser.tabMenu(for: tab)
    }

    @objc private func audioClicked() { tab?.toggleMute() }

    @objc private func closeClicked() {
        // Keep tab widths until the mouse leaves the strip, so the next × lands under the cursor.
        (superview?.superview as? TabStripView)?.freezeWidths()
        if let browser, let tab { browser.close(tab) }
    }
}

/// A small spinning arc in the accent colour, shown on loading tabs.
@MainActor
final class SpinnerView: NSView {
    private let arc = CAShapeLayer()
    var isAnimating = false {
        didSet {
            guard isAnimating != oldValue else { return }
            if isAnimating { start() } else { arc.removeAnimation(forKey: "spin") }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 2
        arc.lineCap = .round
        layer?.addSublayer(arc)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height) - 3
        let rect = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: rect, transform: nil)
        arc.strokeStart = 0
        arc.strokeEnd = 0.7
        if isAnimating { start() }
    }

    override func viewDidMoveToWindow() { if isAnimating { start() } }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { arc.strokeColor = Look.accent.cgColor }
    }
    override var wantsUpdateLayer: Bool { true }

    private func start() {
        arc.removeAnimation(forKey: "spin")
        arc.bounds = bounds
        arc.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 0.8
        spin.repeatCount = .infinity
        arc.add(spin, forKey: "spin")
    }
}

// MARK: - Address bar

final class AddressField: NSTextField {
    var onFocus: (() -> Void)?
    /// Set to add "Paste and Go" to the right-click menu.
    var onPasteAndGo: ((String) -> Void)?

    @objc func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        guard let onPasteAndGo, let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return menu }
        let short = text.count > 40 ? String(text.prefix(40)) + "…" : text
        let item = ClosureMenuItem(title: "Paste and Go to “\(short)”") { onPasteAndGo(text) }
        let at = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }.map { $0 + 1 } ?? 0
        menu.insertItem(item, at: at)
        return menu
    }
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

/// Holds the page, edge to edge under the chrome.
@MainActor
final class CardView: NSView {
    let progress = ProgressLine()
    private let linkStatus = LinkStatus()
    private var linkHide: DispatchWorkItem?
    private(set) var page: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(progress)
        addSubview(linkStatus)
        linkStatus.isHidden = true
    }

    /// Shows the address of the link under the mouse in the bottom-left corner.
    func showLink(_ link: String) {
        linkHide?.cancel()
        if link.isEmpty {
            // A short delay stops it flickering while moving between links.
            let work = DispatchWorkItem { [weak self] in self?.linkStatus.isHidden = true }
            linkHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            return
        }
        linkStatus.text = link.removingPercentEncoding ?? link
        linkStatus.isHidden = false
        needsLayout = true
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

    override func layout() {
        page?.frame = bounds
        progress.frame = NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2)
        let size = linkStatus.fittingSize
        let w = min(size.width, bounds.width * 0.6)
        linkStatus.frame = NSRect(x: 0, y: 0, width: w, height: size.height)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.raised.cgColor
    }
}

/// The link-address bubble in the page's bottom-left corner.
@MainActor
private final class LinkStatus: NSView {
    private let label = makeLabel(size: 12)
    var text = "" { didSet { label.stringValue = text; label.lineBreakMode = .byTruncatingMiddle } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var fittingSize: NSSize {
        NSSize(width: ceil(label.intrinsicContentSize.width) + 20, height: ceil(label.intrinsicContentSize.height) + 8)
    }
    override func layout() {
        let lh = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 10, y: (bounds.height - lh) / 2, width: bounds.width - 20, height: lh)
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Look.menu.cgColor
        layer?.borderColor = Look.divider.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 6
        layer?.maskedCorners = [.layerMaxXMaxYCorner]
        label.textColor = Look.fgSecondary
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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

/// The new-tab page: a search box and shortcuts (yours plus your most visited sites).
/// Native, so an empty tab costs no page process.
@MainActor
final class NewTabView: NSView {
    /// Called with what was typed when Enter is pressed in the search box.
    var onSubmit: ((String) -> Void)?
    private var open: ((URL) -> Void)?
    private let search = SearchPill()
    private var tiles: [ShortcutTile] = []
    private let addTile = ShortcutTile(title: "Add shortcut", url: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        search.onSubmit = { [weak self] text in self?.onSubmit?(text) }
        addTile.onClick = { [weak self] in self?.addShortcut() }
        addSubview(search)
        addSubview(addTile)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func reload(open: @escaping (URL) -> Void) {
        self.open = open
        search.placeholder = "Search \(SettingsStore.shared.settings.searchEngineName) or type a URL"
        rebuildTiles()
    }

    /// Re-reads the search engine name and shortcuts after a settings change. Typed text stays.
    func refresh() {
        guard open != nil else { return }
        search.placeholder = "Search \(SettingsStore.shared.settings.searchEngineName) or type a URL"
        rebuildTiles()
    }

    private func rebuildTiles() {
        tiles.forEach { $0.removeFromSuperview() }
        let show = SettingsStore.shared.settings.showShortcuts
        addTile.isHidden = !show
        tiles = (show ? Shortcuts.shared.list() : []).map { shortcut in
            let tile = ShortcutTile(title: shortcut.title, url: shortcut.url)
            tile.onClick = { [weak self] in self?.open?(shortcut.url) }
            tile.onRemove = { [weak self] in Shortcuts.shared.remove(shortcut.url); self?.rebuildTiles() }
            tile.onAdd = { [weak self] in self?.addShortcut() }
            addSubview(tile)
            return tile
        }
        addTile.isHidden = !show || tiles.count >= Shortcuts.limit
        needsLayout = true
    }

    /// Asks for a name and address, then adds the shortcut.
    private func addShortcut() {
        let alert = NSAlert()
        alert.messageText = "Add shortcut"
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let name = NSTextField(string: "")
        name.placeholderString = "Name"
        let address = NSTextField(string: "")
        address.placeholderString = "URL, e.g. youtube.com"
        let stack = NSStackView(views: [name, address])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: 56)
        name.frame.size.width = 280
        address.frame.size.width = 280
        alert.accessoryView = stack
        alert.window.initialFirstResponder = name
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn,
                  let url = SettingsStore.shared.settings.resolve(address.stringValue),
                  !address.stringValue.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            let title = name.stringValue.trimmingCharacters(in: .whitespaces)
            Shortcuts.shared.add(title: title.isEmpty ? (url.host() ?? url.absoluteString) : title, url: url)
            self?.rebuildTiles()
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: finish) } else { finish(alert.runModal()) }
    }

    override func layout() {
        let w = bounds.width
        let rest = max(48, bounds.height * 0.22)
        // Same size and place focused or not; focus only changes the border.
        let searchWidth = min(580, w - 48)
        search.frame = NSRect(x: (w - searchWidth) / 2, y: rest, width: searchWidth, height: 48)
        let tileW: CGFloat = 104, tileH: CGFloat = 100, gap: CGFloat = 12
        let all = tiles + (addTile.isHidden ? [] : [addTile])
        let perRow = max(1, min(5, Int((w - 48 + gap) / (tileW + gap))))
        for (i, tile) in all.enumerated() {
            let row = i / perRow, col = i % perRow
            let inRow = min(perRow, all.count - row * perRow)
            let rowWidth = CGFloat(inRow) * tileW + CGFloat(inRow - 1) * gap
            tile.frame = NSRect(x: (w - rowWidth) / 2 + CGFloat(col) * (tileW + gap),
                                y: rest + 48 + 40 + CGFloat(row) * (tileH + gap), width: tileW, height: tileH)
        }
    }

    /// Clicking the page outside the box ends editing. The typed text stays.
    override func mouseDown(with event: NSEvent) {
        if search.isEditing { window?.makeFirstResponder(self) }
    }
    override var acceptsFirstResponder: Bool { true }
}

/// The New Tab search box. A real text field: type and press Enter to search or go.
@MainActor
private final class SearchPill: NSView, NSTextFieldDelegate {
    var onSubmit: ((String) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var placeholder = "" {
        didSet {
            field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
                .foregroundColor: Look.fgSecondary, .font: NSFont.systemFont(ofSize: 15)])
        }
    }
    private(set) var isEditing = false
    private let icon = NSImageView()
    private let field = AddressField()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        icon.image = Icons.symbol("magnifyingglass", pointSize: 15)
        icon.imageScaling = .scaleNone
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.onFocus = { [weak self] in self?.setEditing(true) }
        [icon, field].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private func setEditing(_ on: Bool) {
        guard on != isEditing else { return }
        isEditing = on
        needsDisplay = true
        onFocusChange?(on)
    }

    func controlTextDidEndEditing(_ obj: Notification) { setEditing(false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { onSubmit?(text) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            window?.makeFirstResponder(superview)
            return true
        default: return false
        }
    }

    override func layout() {
        let h = bounds.height
        icon.frame = NSRect(x: 18, y: (h - 20) / 2, width: 20, height: 20)
        let fh = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: 48, y: floor((h - fh) / 2), width: bounds.width - 64, height: fh)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = Look.metrics.radius(for: bounds.height)
        layer?.backgroundColor = (isEditing ? Look.raised : Look.field).cgColor
        layer?.borderWidth = isEditing ? 1.5 : 0
        layer?.borderColor = Look.accent.cgColor
        icon.contentTintColor = Look.fgSecondary
        field.textColor = Look.fg
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
}

/// A shortcut on the New Tab page. Hover shows a ⋯ button with Add and Remove.
/// With no URL it's the "Add shortcut" tile.
@MainActor
private final class ShortcutTile: HoverButton {
    var onClick: (() -> Void)?
    var onAdd: (() -> Void)?
    var onRemove: (() -> Void)?
    private let circle = ColorView { Look.field }
    private let icon = NSImageView()
    private let label = makeLabel(size: 12)
    private let more = HoverButton()
    private var inside = false

    init(title: String, url: URL?) {
        super.init(frame: .zero)
        toolTip = url?.absoluteString
        target = self
        action = #selector(clicked)
        if let url {
            icon.image = Icons.fit(Favicons.cached(for: url), side: 24) ?? Icons.symbol("globe", pointSize: 18)
        } else {
            icon.image = Icons.symbol("plus", pointSize: 18)
        }
        icon.imageScaling = .scaleNone
        icon.contentTintColor = Look.fgSecondary
        label.stringValue = title
        label.alignment = .center
        label.textColor = Look.fg
        more.image = Icons.symbol("ellipsis", pointSize: 12, weight: .semibold)
        more.imageScaling = .scaleNone
        more.cornerRadius = 11
        more.toolTip = "More"
        more.target = self
        more.action = #selector(showMore)
        more.isHidden = true
        [circle, icon, label, more].forEach(addSubview)
        if url == nil { more.removeFromSuperview() }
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
        more.frame = NSRect(x: w - 26, y: 4, width: 22, height: 22)
    }

    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); more.isHidden = false }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); more.isHidden = true }

    @objc private func clicked() { onClick?() }

    @objc private func showMore() {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Add Shortcut…", image: Icons.symbol("plus")) { [weak self] in self?.onAdd?() })
        menu.addItem(ClosureMenuItem(title: "Remove", image: Icons.symbol("trash")) { [weak self] in self?.onRemove?() })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 2), in: more)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard more.superview != nil else { return nil }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Add Shortcut…") { [weak self] in self?.onAdd?() })
        menu.addItem(ClosureMenuItem(title: "Remove") { [weak self] in self?.onRemove?() })
        return menu
    }
}

/// The tab strip's clipping area. Fades its edges while tabs are scrolled out of sight.
@MainActor
final class TabClipView: NSView {
    var fadeStart = false { didSet { if fadeStart != oldValue { updateMask() } } }
    var fadeEnd = false { didSet { if fadeEnd != oldValue { updateMask() } } }
    var vertical = false { didSet { if vertical != oldValue { updateMask() } } }
    private let mask = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }

    override func layout() {
        super.layout()
        updateMask()
    }

    private func updateMask() {
        let length = vertical ? bounds.height : bounds.width
        guard fadeStart || fadeEnd, length > 0 else { layer?.mask = nil; return }
        let edge = min(24 / length, 0.25)
        let clear = NSColor.clear.cgColor, solid = NSColor.black.cgColor
        mask.colors = [fadeStart ? clear : solid, solid, solid, fadeEnd ? clear : solid]
        mask.locations = [0, NSNumber(value: Double(edge)), NSNumber(value: Double(1 - edge)), 1]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.startPoint = vertical ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0, y: 0.5)
        mask.endPoint = vertical ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 1, y: 0.5)
        mask.frame = bounds
        CATransaction.commit()
        layer?.mask = mask
    }
}
