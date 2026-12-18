import AppKit
import WebKit

/// The browser window: tab strip, toolbar, page area. Also the extension "window".
@MainActor
final class Browser: NSWindowController, NSWindowDelegate {
    let settings: Settings
    let extensions = ExtensionHost()
    private(set) var tabs: [Tab] = []
    private(set) weak var activeTab: Tab?
    private let userContent = WKUserContentController()
    private var memory: MemoryManager!
    private var saveWork: DispatchWorkItem?

    private let tabStrip = NSStackView()
    private var tabStripWidth: NSLayoutConstraint!
    private let address = NSTextField()
    private let backButton = Browser.symbolButton("chevron.left", "Back")
    private let forwardButton = Browser.symbolButton("chevron.right", "Forward")
    private let reloadButton = Browser.symbolButton("arrow.clockwise", "Reload")
    private let newTabButton = Browser.symbolButton("plus", "New Tab")
    private let extensionBar = NSStackView()
    private var extensionButtons: [String: NSButton] = [:]
    private let content = NSView()
    private let emptyView = EmptyTabView()

    init(settings: Settings) {
        self.settings = settings
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 500, height: 300)
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName("PebbleBrowserMain") { window.center() }
        window.setFrameAutosaveName("PebbleBrowserMain")
        extensions.browser = self
        reloadCustomizations()
        buildUI()
        memory = MemoryManager(browser: self, settings: settings)
        extensions.controller.didOpenWindow(self)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func webViewConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.webExtensionController = extensions.controller
        config.userContentController = userContent
        config.mediaTypesRequiringUserActionForPlayback = settings.blockAutoplay ? .all : []
        config.preferences.isElementFullscreenEnabled = true
        // Without a Safari version token some sites (Google included) serve fallback pages.
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        return config
    }

    /// Re-reads user.css and UserScripts/. Applies to pages loaded after this.
    func reloadCustomizations() {
        UserScripts.install(into: userContent)
    }

    // MARK: Tabs

    @discardableResult
    func openTab(url: URL?, select: Bool = true, after: Tab? = nil) -> Tab {
        let tab = Tab(browser: self, url: url)
        insert(tab, after: after, select: select)
        return tab
    }

    func adoptTab(_ tab: Tab, after: Tab?) {
        insert(tab, after: after, select: true)
    }

    private func insert(_ tab: Tab, after: Tab?, select: Bool) {
        let index = after.flatMap { tabs.firstIndex(of: $0) }.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: index)
        extensions.controller.didOpenTab(tab)
        if select { self.select(tab) } else { rebuildTabStrip() }
        scheduleSave()
    }

    func select(_ tab: Tab) {
        if tab === activeTab, !content.subviews.isEmpty { return }
        let previous = activeTab
        previous?.lastActive = Date()
        activeTab = tab
        tab.lastActive = Date()
        showActiveTab()
        extensions.controller.didActivateTab(tab, previousActiveTab: previous)
        memory.enforceCap()
        scheduleSave()
    }

    private func showActiveTab() {
        guard let tab = activeTab else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        let view: NSView = tab.isBlank ? emptyView : tab.load()
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor),
            view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        rebuildTabStrip()
        updateToolbar()
        window?.makeFirstResponder(tab.isBlank ? address : view)
    }

    func navigate(_ tab: Tab, to url: URL) {
        let wasBlank = tab.isBlank
        tab.navigate(to: url)
        if wasBlank, tab === activeTab { showActiveTab() }
    }

    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        let wasActive = tab === activeTab
        tabs.remove(at: index)
        tab.unload()
        extensions.controller.didCloseTab(tab, windowIsClosing: false)
        if tabs.isEmpty { activeTab = nil; window?.performClose(nil); return }
        if wasActive {
            activeTab = nil
            select(tabs[min(index, tabs.count - 1)])
        } else {
            rebuildTabStrip()
        }
        scheduleSave()
    }

    func tabDidChange(_ tab: Tab, _ changes: WKWebExtension.TabChangedProperties) {
        rebuildTabStrip()
        if tab === activeTab { updateToolbar() }
        if !changes.isEmpty { extensions.controller.didChangeTabProperties(changes, for: tab) }
        if changes.contains(.URL) || changes.contains(.title) { scheduleSave() }
    }

    // MARK: Session

    private struct SavedTab: Codable { var url: String?; var title: String; var state: Data? }
    private struct Session: Codable { var tabs: [SavedTab]; var active: Int }
    private static var sessionFile: URL { Settings.dir.appendingPathComponent("session.json") }

    func restoreSession() {
        if let data = try? Data(contentsOf: Self.sessionFile),
           let session = try? JSONDecoder().decode(Session.self, from: data), !session.tabs.isEmpty {
            for saved in session.tabs {
                let tab = Tab(browser: self, url: saved.url.flatMap(URL.init(string:)), title: saved.title, state: saved.state)
                tabs.append(tab)
                extensions.controller.didOpenTab(tab)
            }
            // Only the active tab loads now; the rest load when clicked.
            select(tabs[min(max(session.active, 0), tabs.count - 1)])
        } else {
            openTab(url: settings.resolve(settings.homePage))
        }
    }

    func saveSession() {
        saveWork?.cancel()
        let saved = tabs.map { SavedTab(url: $0.currentURL?.absoluteString, title: $0.title, state: $0.stateData) }
        let session = Session(tabs: saved, active: activeTab.flatMap { tabs.firstIndex(of: $0) } ?? 0)
        if let data = try? JSONEncoder().encode(session) { try? data.write(to: Self.sessionFile, options: .atomic) }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveSession() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func windowWillClose(_ notification: Notification) {
        saveSession()
        extensions.controller.didCloseWindow(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        extensions.controller.didFocusWindow(self)
    }

    // MARK: UI

    private func buildUI() {
        let root = NSView()
        window!.contentView = root

        tabStrip.orientation = .horizontal
        tabStrip.distribution = .fillEqually
        tabStrip.spacing = 4

        address.placeholderString = "Search Google or enter address"
        address.bezelStyle = .roundedBezel
        address.lineBreakMode = .byTruncatingTail
        address.usesSingleLineMode = true
        address.cell?.isScrollable = true
        address.target = self
        address.action = #selector(addressEntered)

        backButton.action = #selector(goBack(_:))
        forwardButton.action = #selector(goForward(_:))
        reloadButton.action = #selector(reloadPage(_:))
        newTabButton.action = #selector(newTab(_:))
        [backButton, forwardButton, reloadButton, newTabButton].forEach { $0.target = self }

        extensionBar.orientation = .horizontal
        extensionBar.spacing = 2

        let toolbar = NSStackView(views: [backButton, forwardButton, reloadButton, address, extensionBar])
        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        toolbar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)

        content.wantsLayer = true
        let views: [NSView] = [tabStrip, newTabButton, toolbar, content]
        views.forEach { $0.translatesAutoresizingMaskIntoConstraints = false; root.addSubview($0) }

        tabStripWidth = tabStrip.widthAnchor.constraint(equalToConstant: 200)
        tabStripWidth.priority = .defaultLow
        NSLayoutConstraint.activate([
            tabStrip.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            tabStrip.heightAnchor.constraint(equalToConstant: 26),
            tabStrip.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 80),
            tabStripWidth,
            newTabButton.leadingAnchor.constraint(equalTo: tabStrip.trailingAnchor, constant: 4),
            newTabButton.centerYAnchor.constraint(equalTo: tabStrip.centerYAnchor),
            newTabButton.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),

            toolbar.topAnchor.constraint(equalTo: tabStrip.bottomAnchor, constant: 6),
            toolbar.heightAnchor.constraint(equalToConstant: 30),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            content.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 6),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    private func rebuildTabStrip() {
        tabStrip.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for tab in tabs {
            let view = TabView(title: tab.title, selected: tab === activeTab, loaded: tab.isLoaded || tab === activeTab,
                               loading: tab.webView?.isLoading ?? false)
            view.onSelect = { [weak self, weak tab] in if let tab { self?.select(tab) } }
            view.onClose = { [weak self, weak tab] in if let tab { self?.close(tab) } }
            tabStrip.addArrangedSubview(view)
        }
        tabStripWidth.constant = CGFloat(tabs.count) * 200
        window?.title = activeTab?.title ?? "Pebble"
    }

    private func updateToolbar() {
        let webView = activeTab?.webView
        backButton.isEnabled = webView?.canGoBack ?? false
        forwardButton.isEnabled = webView?.canGoForward ?? false
        let loading = webView?.isLoading ?? false
        reloadButton.image = NSImage(systemSymbolName: loading ? "xmark" : "arrow.clockwise", accessibilityDescription: "Reload")
        if address.currentEditor() == nil {
            address.stringValue = activeTab?.currentURL?.absoluteString ?? ""
        }
    }

    func setExtensionButtons(_ contexts: [WKWebExtensionContext]) {
        extensionBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        extensionButtons.removeAll()
        for context in contexts {
            let ext = context.webExtension
            let icon = ext.actionIcon(for: NSSize(width: 16, height: 16)) ?? ext.icon(for: NSSize(width: 16, height: 16))
            let button = NSButton(image: icon ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)!,
                                  target: self, action: #selector(extensionClicked(_:)))
            button.isBordered = false
            button.toolTip = ext.displayName
            button.identifier = NSUserInterfaceItemIdentifier(context.uniqueIdentifier)
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            extensionBar.addArrangedSubview(button)
            extensionButtons[context.uniqueIdentifier] = button
        }
    }

    func button(for context: WKWebExtensionContext) -> NSButton? { extensionButtons[context.uniqueIdentifier] }

    @objc private func extensionClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let context = extensions.contexts.first(where: { $0.uniqueIdentifier == id }) else { return }
        context.performAction(for: activeTab)
    }

    @objc private func addressEntered() {
        guard let tab = activeTab, let url = settings.resolve(address.stringValue) else { return }
        navigate(tab, to: url)
        if let webView = tab.webView { window?.makeFirstResponder(webView) }
    }

    // MARK: Menu actions (reached through the responder chain)

    @objc func newTab(_ sender: Any?) { openTab(url: settings.resolve(settings.homePage)) }
    @objc func closeTab(_ sender: Any?) { if let activeTab { close(activeTab) } }
    @objc func focusAddress(_ sender: Any?) { window?.makeFirstResponder(address); address.selectText(nil) }
    @objc func goBack(_ sender: Any?) { activeTab?.webView?.goBack() }
    @objc func goForward(_ sender: Any?) { activeTab?.webView?.goForward() }
    @objc func reloadPage(_ sender: Any?) {
        guard let webView = activeTab?.webView else { return }
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }
    @objc func zoomIn(_ sender: Any?) { activeTab?.webView.map { $0.pageZoom = min($0.pageZoom + 0.1, 3) } }
    @objc func zoomOut(_ sender: Any?) { activeTab?.webView.map { $0.pageZoom = max($0.pageZoom - 0.1, 0.3) } }
    @objc func zoomReset(_ sender: Any?) { activeTab?.webView?.pageZoom = 1 }
    @objc func nextTab(_ sender: Any?) { cycleTab(1) }
    @objc func previousTab(_ sender: Any?) { cycleTab(-1) }
    @objc func selectTabNumber(_ sender: NSMenuItem) {
        guard !tabs.isEmpty else { return }
        select(sender.tag == 9 ? tabs[tabs.count - 1] : tabs[min(sender.tag - 1, tabs.count - 1)])
    }
    @objc func openPebbleFolder(_ sender: Any?) { NSWorkspace.shared.open(Settings.dir) }
    @objc func reloadCustomizationsAction(_ sender: Any?) { reloadCustomizations(); activeTab?.webView?.reload() }

    private func cycleTab(_ step: Int) {
        guard let tab = activeTab, let i = tabs.firstIndex(of: tab), tabs.count > 1 else { return }
        select(tabs[(i + step + tabs.count) % tabs.count])
    }

    private static func symbolButton(_ symbol: String, _ label: String) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: nil, action: nil)
        button.isBordered = false
        button.toolTip = label
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }
}

// MARK: - Extension window

extension Browser: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { activeTab }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window else { return .normal }
        if window.isMiniaturized { return .minimized }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        return window.isZoomed ? .maximized : .normal
    }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { window?.frame ?? .zero }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { window?.screen?.frame ?? .zero }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        window?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }
}

// MARK: - Small views

/// One tab in the strip. Click selects, the x (or a middle click) closes.
final class TabView: NSView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    private let selected: Bool

    init(title: String, selected: Bool, loaded: Bool, loading: Bool) {
        self.selected = selected
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        toolTip = title

        let label = NSTextField(labelWithString: loading ? "◌ " + title : title)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = loaded ? .labelColor : .secondaryLabelColor   // grey = unloaded, no memory used
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")!,
                             target: self, action: #selector(closeClicked))
        close.isBordered = false
        close.imageScaling = .scaleProportionallyDown

        [label, close].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 14),
            close.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = selected ? NSColor.labelColor.withAlphaComponent(0.12).cgColor
                                          : NSColor.labelColor.withAlphaComponent(0.04).cgColor
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onSelect?() }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose?() } }
    @objc private func closeClicked() { onClose?() }
}

/// Shown for a new tab. Native, so an empty tab costs no page process.
final class EmptyTabView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let label = NSTextField(labelWithString: "Pebble")
        label.font = .systemFont(ofSize: 44, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        label.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
        label.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -40).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
}
