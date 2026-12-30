import AppKit
import WebKit

/// Everything above the page: window buttons, tabs, toolbar, bookmarks bar and find bar.
/// Laid out by hand from the Layout, Spacing and Tab style settings, so nothing overlaps.
@MainActor
final class ChromeView: NSView {
    let windowButtons = WindowButtons()
    let tabStrip = TabStripView()
    let address = AddressBar()
    let bookmarks = BookmarksBar()
    let findBar = FindBar()
    /// Back, forward, reload, home.
    var navButtons: [NSButton] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; navButtons.forEach(addSubview) } }
    /// Pinned extension buttons.
    var pinned: [NSView] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; pinned.forEach(addSubview); needsLayout = true } }
    /// Puzzle piece (only with an extension enabled), Pebble look button, ☰.
    var endButtons: [NSButton] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; endButtons.forEach(addSubview) } }

    private let toolbarFill = ColorView { Look.raised }
    private let tabFill = ColorView { Look.raised }
    private let separator = ColorView { Look.divider }
    private var layoutMode: Settings.Layout = .standard
    private var style: Settings.TabStyle = .pill
    private var buttonsStyle: Settings.WindowButtons = .macOS
    private var buttonsOnRight = false
    private var bookmarksVisible = true
    /// The tabs are in the sidebar, so the chrome is only a toolbar.
    private var vertical = false
    var showFind = false { didSet { findBar.isHidden = !showFind; needsLayout = true; superview?.needsLayout = true } }
    /// In full screen macOS hides the system buttons, so Pebble always draws its own there.
    var fullScreen = false {
        didSet {
            windowButtons.style = fullScreen && buttonsStyle == .system ? .macOS : buttonsStyle
            needsLayout = true
        }
    }
    private(set) var totalHeight: CGFloat = 90
    private var buttonRow: CGFloat = 42

    /// Centres the native close, minimise and full-screen buttons in the top row. AppKit puts them
    /// in a 28-point title bar, so the title bar container is stretched to the row's height.
    func alignSystemButtons() {
        guard let window, !fullScreen, buttonsStyle == .system,
              let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview, let container = titlebar.superview else { return }
        let h = max(buttonRow, 28)
        if container.frame.height != h {
            container.frame = NSRect(x: container.frame.minX, y: window.frame.height - h,
                                     width: container.frame.width, height: h)
            titlebar.frame = container.bounds
        }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(kind) else { continue }
            let y = ((h - button.frame.height) / 2).rounded()
            if button.frame.minY != y { button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y)) }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        [toolbarFill, tabFill, separator, windowButtons, tabStrip, address, bookmarks, findBar].forEach(addSubview)
        findBar.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func configure(_ s: Settings, bookmarksVisible: Bool) {
        layoutMode = s.layout
        style = s.tabStyle
        buttonsStyle = s.windowButtons
        buttonsOnRight = s.windowButtonsOnRight
        windowButtons.style = fullScreen && s.windowButtons == .system ? .macOS : s.windowButtons
        windowButtons.isHidden = s.windowButtons == .system
        tabStrip.style = s.tabStyle
        tabStrip.fill = s.fillTabs
        vertical = s.verticalTabs
        tabStrip.vertical = vertical
        tabStrip.joinsBelow = s.layout != .tabsBelow
        self.bookmarksVisible = bookmarksVisible
        bookmarks.isHidden = !bookmarksVisible
        needsLayout = true
        superview?.needsLayout = true
    }

    func setBookmarksVisible(_ on: Bool) {
        guard on != bookmarksVisible else { return }
        bookmarksVisible = on
        bookmarks.isHidden = !on
        needsLayout = true
        superview?.needsLayout = true
    }

    /// Height the chrome needs at the current settings.
    func measure() -> CGFloat {
        let m = Look.metrics
        var h: CGFloat
        switch layoutMode {
        case _ where vertical: h = m.toolbarRow
        case .oneRow: h = max(m.tabRow, m.toolbarRow)
        default: h = m.tabRow + m.toolbarRow
        }
        if bookmarksVisible { h += m.bookmarksRow }
        if showFind { h += 40 }
        return h
    }

    override func layout() {
        let m = Look.metrics
        let w = bounds.width
        totalHeight = measure()

        // Space kept clear for the window buttons.
        let showOwn = buttonsStyle != .system || fullScreen
        let ownWidth = windowButtons.width + 2 * m.pad + 6
        var left = m.pad, right = m.pad
        if buttonsStyle == .system && !fullScreen { left = 80 }
        if showOwn { if buttonsOnRight { right = ownWidth } else { left = ownWidth } }
        windowButtons.isHidden = !showOwn

        var y: CGFloat = 0
        tabFill.isHidden = true
        toolbarFill.isHidden = style != .connected || (layoutMode == .oneRow && !vertical)

        func placeWindowButtons(rowY: CGFloat, rowH: CGFloat) {
            let bw = windowButtons.width
            let x = buttonsOnRight ? w - m.pad - 6 - bw : m.pad + 6
            windowButtons.frame = NSRect(x: x, y: rowY, width: bw, height: rowH)
        }

        switch layoutMode {
        case _ where vertical:
            placeWindowButtons(rowY: 0, rowH: m.toolbarRow)
            layoutToolbar(NSRect(x: left, y: 0, width: max(0, w - left - right), height: m.toolbarRow))
            toolbarFill.frame = NSRect(x: 0, y: 0, width: w, height: m.toolbarRow)
            y = m.toolbarRow
        case .standard, .autoHide:
            placeWindowButtons(rowY: 0, rowH: m.tabRow)
            tabStrip.frame = NSRect(x: left, y: 0, width: max(0, w - left - right), height: m.tabRow)
            y = m.tabRow
            toolbarFill.frame = NSRect(x: 0, y: y, width: w, height: m.toolbarRow)
            layoutToolbar(NSRect(x: m.pad, y: y, width: w - 2 * m.pad, height: m.toolbarRow))
            y += m.toolbarRow
        case .tabsBelow:
            placeWindowButtons(rowY: 0, rowH: m.toolbarRow)
            layoutToolbar(NSRect(x: left, y: 0, width: max(0, w - left - right), height: m.toolbarRow))
            toolbarFill.frame = NSRect(x: 0, y: 0, width: w, height: m.toolbarRow)
            y = m.toolbarRow
            tabStrip.frame = NSRect(x: m.pad, y: y, width: w - 2 * m.pad, height: m.tabRow)
            y += m.tabRow
        case .oneRow:
            let h = max(m.tabRow, m.toolbarRow)
            placeWindowButtons(rowY: 0, rowH: h)
            let rect = NSRect(x: left, y: 0, width: max(0, w - left - right), height: h)
            layoutToolbar(rect, addressWidth: min(max(rect.width * 0.3, 220), 440), tabsAfterAddress: true)
            y = h
        }

        switch layoutMode {
        case _ where vertical: buttonRow = m.toolbarRow
        case .standard, .autoHide: buttonRow = m.tabRow
        case .tabsBelow: buttonRow = m.toolbarRow
        case .oneRow: buttonRow = max(m.tabRow, m.toolbarRow)
        }
        alignSystemButtons()

        bookmarks.frame = NSRect(x: m.pad, y: y, width: w - 2 * m.pad, height: m.bookmarksRow)
        if bookmarksVisible { y += m.bookmarksRow }
        findBar.frame = NSRect(x: m.pad, y: y, width: w - 2 * m.pad, height: 40)
        if showFind { y += 40 }
        separator.frame = NSRect(x: 0, y: totalHeight - 1, width: w, height: 1)
    }

    /// Lays out nav buttons, the address bar and end buttons in one row.
    /// In One row layout the tabs sit between the address bar and the end buttons.
    private func layoutToolbar(_ rect: NSRect, addressWidth: CGFloat? = nil, tabsAfterAddress: Bool = false) {
        let m = Look.metrics
        let b = m.button
        let by = rect.minY + (rect.height - b) / 2
        var x = rect.minX
        for button in navButtons where !button.isHidden {
            button.frame = NSRect(x: x, y: by, width: b, height: b)
            x += b + m.gap
        }
        x += m.gap
        var end = rect.maxX
        for button in endButtons.reversed() where !button.isHidden {
            end -= b
            button.frame = NSRect(x: end, y: by, width: b, height: b)
            end -= m.gap
        }
        for view in pinned.reversed() {
            end -= b
            view.frame = NSRect(x: end, y: by, width: b, height: b)
            end -= m.gap
        }
        end -= m.gap
        let fieldY = rect.minY + (rect.height - m.field) / 2
        if tabsAfterAddress {
            let aw = min(addressWidth ?? 300, max(0, end - x))
            address.frame = NSRect(x: x, y: fieldY, width: aw, height: m.field)
            let tx = x + aw + m.pad
            tabStrip.frame = NSRect(x: tx, y: rect.minY, width: max(0, end - tx), height: rect.height)
        } else {
            address.frame = NSRect(x: x, y: fieldY, width: max(0, end - x), height: m.field)
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    /// Empty chrome drags the window; double-click zooms, like a title bar.
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil); return }
        window?.performDrag(with: event)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.bg.cgColor }
}

/// The left column that holds the tabs when they're vertical. Drag its right edge to resize it.
@MainActor
final class SidebarView: NSView {
    static let widths: ClosedRange<CGFloat> = 150...400
    /// Called while the edge is dragged, and once more with `done` when it's released.
    var onResize: ((_ width: CGFloat, _ done: Bool) -> Void)?
    var strip: TabStripView? {
        didSet {
            guard strip !== oldValue else { return }
            if let strip { addSubview(strip, positioned: .below, relativeTo: handle) }
        }
    }
    /// Room kept clear at the top for the window buttons (Auto-hide layout).
    var topInset: CGFloat = 0 { didSet { needsLayout = true } }
    private let separator = ColorView { Look.divider }
    private let handle = ResizeHandle()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        addSubview(separator)
        addSubview(handle)
        handle.onDrag = { [weak self] x, done in
            let width = min(max(x, SidebarView.widths.lowerBound), SidebarView.widths.upperBound)
            self?.onResize?(width, done)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        let m = Look.metrics
        let w = bounds.width, h = bounds.height
        separator.frame = NSRect(x: w - 1, y: 0, width: 1, height: h)
        handle.frame = NSRect(x: w - 5, y: 0, width: 5, height: h)
        // Connected tabs run right up to the page; the other styles are padded on both sides.
        let right = strip?.style == .connected ? 0 : m.pad
        strip?.frame = NSRect(x: m.pad, y: topInset + m.gap, width: max(0, w - m.pad - right),
                              height: max(0, h - topInset - m.gap - m.pad))
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.bg.cgColor }
    override var mouseDownCanMoveWindow: Bool { false }

    private final class ResizeHandle: NSView {
        var onDrag: ((_ x: CGFloat, _ done: Bool) -> Void)?
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            guard let window, let sidebar = superview else { return }
            let grab = sidebar.bounds.width - sidebar.convert(event.locationInWindow, from: nil).x
            var x = sidebar.bounds.width
            var moved = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
                x = sidebar.convert(next.locationInWindow, from: nil).x + grab
                moved = true
                onDrag?(x, false)
            }
            if moved { onDrag?(x, true) }
        }
    }
}

/// The window's content: chrome above a page card, with the tab sidebar beside it when tabs are vertical. With Auto-hide the chrome slides
/// in over the page when the mouse reaches the top of the window.
@MainActor
final class RootView: NSView {
    let chrome = ChromeView()
    let card = CardView()
    let sidebar = SidebarView()
    /// Width of the vertical tabs, or nil when tabs are along the top.
    var sidebarWidth: CGFloat? { didSet { needsLayout = true } }
    var autoHide = false { didSet { needsLayout = true } }
    var revealed = false { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(card)
        addSubview(sidebar)
        addSubview(chrome)
        sidebar.isHidden = true
    }

    /// Puts the tab strip in the sidebar (a width) or back in the chrome (nil).
    func setSidebar(width: CGFloat?) {
        sidebarWidth = width
        sidebar.isHidden = width == nil
        if width != nil {
            sidebar.strip = chrome.tabStrip
        } else if sidebar.strip != nil {
            sidebar.strip = nil
            chrome.addSubview(chrome.tabStrip)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        let h = chrome.measure()
        let w = bounds.width
        let side = sidebarWidth.map { min($0, (w * 0.4).rounded()) } ?? 0
        sidebar.topInset = autoHide ? 30 : 0
        if autoHide {
            chrome.frame = NSRect(x: 0, y: revealed ? 0 : -h - 8, width: w, height: h)
            chrome.layer?.shadowOpacity = revealed ? 0.18 : 0
            chrome.layer?.shadowRadius = 8
            chrome.layer?.shadowOffset = NSSize(width: 0, height: -2)
            card.frame = NSRect(x: side, y: 0, width: w - side, height: bounds.height)
            sidebar.frame = NSRect(x: 0, y: 0, width: side, height: bounds.height)
        } else {
            chrome.frame = NSRect(x: 0, y: 0, width: w, height: h)
            chrome.layer?.shadowOpacity = 0
            // The page fills the window edge to edge; only the chrome above it is padded.
            card.frame = NSRect(x: side, y: h, width: w - side, height: bounds.height - h)
            sidebar.frame = NSRect(x: 0, y: h, width: side, height: bounds.height - h)
        }
    }

    /// Redraws every view so colour and size changes show at once.
    func restyleAll() {
        func walk(_ view: NSView) {
            view.needsDisplay = true
            view.needsLayout = true
            // WKWebViews draw themselves; don't walk into them.
            view.subviews.filter { !($0 is WKWebView) }.forEach(walk)
        }
        walk(self)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Look.bg.cgColor }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil); return }
        window?.performDrag(with: event)
    }
}
