import AppKit
import WebKit

/// A view filled with a colour that follows light/dark mode.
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

// MARK: - Tab

/// One tab, drawn like Chrome: the selected tab takes the toolbar colour and joins it.
/// Drag to reorder, right-click for options, middle-click to close.
@MainActor
final class TabView: NSView {
    private weak var browser: Browser?
    private weak var tab: Tab?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let closeButton = HoverButton()
    private let divider = ColorView { Palette.divider }
    private var selected = false
    private var hovering = false { didSet { refresh() } }

    init(browser: Browser, tab: Tab) {
        self.browser = browser
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]   // top corners (layer is flipped)

        icon.imageScaling = .scaleNone
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        closeButton.image = Icons.symbol("xmark", pointSize: 9, weight: .semibold)
        closeButton.imageScaling = .scaleNone
        closeButton.cornerRadius = 8
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Close Tab"

        [icon, label, closeButton, divider].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Icons.size),
            icon.heightAnchor.constraint(equalToConstant: Icons.size),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 1),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.centerYAnchor.constraint(equalTo: centerYAnchor),
            divider.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(title: String, icon image: NSImage?, selected: Bool, nextSelected: Bool, loaded: Bool,
                   loading: Bool, accent: NSColor) {
        self.selected = selected
        label.stringValue = title
        toolTip = title
        label.textColor = selected ? .labelColor : (loaded ? .secondaryLabelColor : .tertiaryLabelColor)
        if loading {
            icon.image = Icons.symbol("circle.dotted", pointSize: 13)
            icon.contentTintColor = accent
        } else if let image {
            icon.image = Icons.fit(image)
            icon.contentTintColor = nil
        } else {
            icon.image = Icons.symbol("globe", pointSize: 13)
            icon.contentTintColor = Palette.icon
        }
        divider.isHidden = selected || nextSelected
        refresh()
    }

    private func refresh() {
        closeButton.isHidden = !(selected || hovering)
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = selected ? Palette.toolbar.cgColor : (hovering ? Palette.hover.cgColor : nil)
        layer?.maskedCorners = selected ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                                        : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner, .layerMinXMinYCorner, .layerMaxXMinYCorner]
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
        browser.select(tab)
        // Drag to reorder: follow the mouse until it's released.
        let start = event.locationInWindow
        var dragging = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            if !dragging, abs(next.locationInWindow.x - start.x) < 5 { continue }
            dragging = true
            guard let strip = superview as? NSStackView, !strip.arrangedSubviews.isEmpty else { continue }
            let x = strip.convert(next.locationInWindow, from: nil).x
            let width = strip.bounds.width / CGFloat(strip.arrangedSubviews.count)
            browser.moveTab(tab, to: Int(x / max(width, 1)))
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

/// The address pill: site status icon, the address, and the bookmark star.
/// Shows a short address (no https://www.) until you click it.
@MainActor
final class AddressBar: NSView {
    let field = AddressField()
    let star = ToolbarButton(symbol: "star", label: "Bookmark This Page", side: 24)
    private let status = NSImageView()
    var accent: NSColor = .systemBlue { didSet { needsDisplay = true } }
    private(set) var focused = false

    var url: URL? { didSet { if !focused { showShort() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 15

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.placeholderString = "Search or type a URL"
        field.onFocus = { [weak self] in self?.setFocused(true) }

        status.imageScaling = .scaleNone
        star.cornerRadius = 12

        [status, field, star].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            status.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.widthAnchor.constraint(equalToConstant: Icons.size),
            status.heightAnchor.constraint(equalToConstant: Icons.size),
            field.leadingAnchor.constraint(equalTo: status.trailingAnchor, constant: 8),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            star.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 4),
            star.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            star.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        showShort()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setFocused(_ on: Bool) {
        guard on != focused else { return }
        focused = on
        if on {
            field.stringValue = url?.absoluteString ?? ""
            // Select everything once the field editor is ready, like Chrome.
            DispatchQueue.main.async { [weak self] in self?.field.currentEditor()?.selectAll(nil) }
            status.image = Icons.symbol("magnifyingglass", pointSize: 13)
            status.contentTintColor = .secondaryLabelColor
        } else {
            showShort()
        }
        needsDisplay = true
    }

    private func showShort() {
        field.stringValue = url.map(Self.short) ?? ""
        let secure = url?.scheme == "https"
        switch url?.scheme {
        case "https": status.image = Icons.symbol("lock.fill", pointSize: 12)
        case "http": status.image = Icons.symbol("exclamationmark.triangle", pointSize: 12)
        case nil: status.image = Icons.symbol("magnifyingglass", pointSize: 13)
        default: status.image = Icons.symbol("doc", pointSize: 12)
        }
        status.contentTintColor = url?.scheme == "http" ? .systemOrange : .secondaryLabelColor
        status.toolTip = secure ? "Connection is secure" : (url?.scheme == "http" ? "Connection is not secure" : nil)
    }

    static func short(_ url: URL) -> String {
        guard let scheme = url.scheme, scheme == "http" || scheme == "https", var host = url.host() else { return url.absoluteString }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var text = host
        if let port = url.port { text += ":\(port)" }
        if url.path() != "/" { text += url.path() }
        if let query = url.query() { text += "?" + query }
        return text.removingPercentEncoding ?? text
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (focused ? Palette.toolbar : Palette.field).cgColor
        layer?.borderWidth = focused ? 2 : 0
        layer?.borderColor = accent.cgColor
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
}

// MARK: - Bookmarks bar

/// Bookmarks bar. Hidden while there are no bookmarks. Ones that don't fit go in the » menu.
@MainActor
final class BookmarksBar: NSView {
    var open: ((URL, Bool) -> Void)?
    private let stack = NSStackView()
    private let overflow = ToolbarButton(symbol: "chevron.right.2", label: "More Bookmarks", side: 24)

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        overflow.target = self
        overflow.action = #selector(showOverflow)
        [stack, overflow].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: overflow.leadingAnchor, constant: -4),
            overflow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            overflow.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var isEmpty: Bool { Bookmarks.shared.items.isEmpty }

    func reload() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, bookmark) in Bookmarks.shared.items.enumerated() {
            guard let url = URL(string: bookmark.url) else { continue }
            let button = BookmarkButton(title: bookmark.title, url: url)
            button.open = { [weak self] newTab in self?.open?(url, newTab) }
            stack.addArrangedSubview(button)
            stack.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: Float(max(1, 999 - i))), for: button)
        }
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
        toolTip = url.absoluteString
        target = self
        action = #selector(clicked)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += 14   // side padding for the hover pill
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
    private let badge = NSTextField(labelWithString: "")

    init(context: WKWebExtensionContext, target: AnyObject, action: Selector) {
        self.context = context
        super.init(frame: .zero)
        self.target = target
        self.action = action
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        toolTip = context.webExtension.displayName
        badge.font = .systemFont(ofSize: 8, weight: .bold)
        badge.textColor = .white
        badge.drawsBackground = true
        badge.backgroundColor = .systemGray
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 4
        badge.layer?.masksToBounds = true
        badge.isHidden = true
        [badge].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(equalToConstant: 28),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            badge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            badge.heightAnchor.constraint(equalToConstant: 11),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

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
        badge.stringValue = " \(text) "
        badge.isHidden = text.isEmpty
        if let label = action?.label, !label.isEmpty { toolTip = label }
        alphaValue = (action?.isEnabled ?? true) ? 1 : 0.5
    }
}

// MARK: - Loading bar

/// Thin loading bar under the toolbar, in the accent colour.
final class ProgressLine: NSView {
    var color: NSColor = .systemBlue { didSet { needsDisplay = true } }
    private var value: Double = 0

    func set(_ value: Double, loading: Bool) {
        self.value = value
        isHidden = !loading || value >= 1
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSRect(x: 0, y: 0, width: bounds.width * value, height: bounds.height).fill()
    }
}

// MARK: - New tab page

/// The new-tab page: a search box and shortcuts to your most visited sites.
/// Native, so it uses no page process.
@MainActor
final class NewTabView: NSView {
    var onSearch: (() -> Void)?
    private var open: ((URL) -> Void)?
    private let grid = NSGridView()
    private let searchLabel = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        let search = SearchPill(label: searchLabel)
        search.onClick = { [weak self] in self?.onSearch?() }

        grid.rowSpacing = 8
        grid.columnSpacing = 8

        let column = NSStackView(views: [search, grid])
        column.orientation = .vertical
        column.spacing = 36
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 160),
            search.widthAnchor.constraint(equalToConstant: 560),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func reload(open: @escaping (URL) -> Void) {
        self.open = open
        searchLabel.stringValue = "Search \(SettingsStore.shared.settings.searchEngineName) or type a URL"
        while grid.numberOfRows > 0 { grid.removeRow(at: 0) }
        let sites = History.shared.topSites(limit: 8).compactMap { site -> (String, URL)? in
            guard let url = URL(string: site.url) else { return nil }
            var host = url.host() ?? site.url
            if host.hasPrefix("www.") { host.removeFirst(4) }
            return (site.title.isEmpty ? host : site.title, url)
        }
        for row in stride(from: 0, to: sites.count, by: 4) {
            let tiles: [NSView] = sites[row..<min(row + 4, sites.count)].map { title, url in
                let tile = ShortcutTile(title: title, url: url)
                tile.onClick = { [weak self] in self?.open?(url) }
                return tile
            }
            grid.addRow(with: tiles)
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Palette.toolbar.cgColor }
}

@MainActor
private final class SearchPill: NSView {
    var onClick: (() -> Void)?

    init(label: NSTextField) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 23
        let icon = NSImageView(image: Icons.symbol("magnifyingglass", pointSize: 15))
        icon.contentTintColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 15)
        label.textColor = .secondaryLabelColor
        let row = NSStackView(views: [icon, label])
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 46),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Palette.field.cgColor }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
}

@MainActor
private final class ShortcutTile: HoverButton {
    var onClick: (() -> Void)?

    init(title: String, url: URL) {
        super.init(frame: .zero)
        cornerRadius = 10
        toolTip = url.absoluteString
        target = self
        action = #selector(clicked)

        let circle = ColorView { Palette.field }
        circle.layer?.cornerRadius = 24
        let icon = NSImageView(image: Icons.fit(Favicons.cached(for: url), side: 24) ?? Icons.symbol("globe", pointSize: 18))
        icon.contentTintColor = Palette.icon
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail

        [circle, icon, label].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 112),
            heightAnchor.constraint(equalToConstant: 104),
            circle.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            circle.centerXAnchor.constraint(equalTo: centerXAnchor),
            circle.widthAnchor.constraint(equalToConstant: 48),
            circle.heightAnchor.constraint(equalToConstant: 48),
            icon.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            label.topAnchor.constraint(equalTo: circle.bottomAnchor, constant: 10),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func clicked() { onClick?() }
}
