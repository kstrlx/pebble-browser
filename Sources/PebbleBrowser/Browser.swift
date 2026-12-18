import AppKit
import WebKit

/// The browser window: tab strip, toolbar, bookmarks bar, page area. Also the extension "window".
@MainActor
final class Browser: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    var settings: Settings { SettingsStore.shared.settings }
    let extensions = ExtensionHost()
    private(set) var tabs: [Tab] = []
    private(set) weak var activeTab: Tab?
    private let userContent = WKUserContentController()
    private var memory: MemoryManager!
    private var saveWork: DispatchWorkItem?
    private var closedTabs: [(url: URL?, title: String, state: Data?, index: Int)] = []

    // Chrome
    private let chromeSolid = ColorView { .windowBackgroundColor }
    private let chromeBlur = NSVisualEffectView()
    private let tabRow = NSView()
    private var tabRowHeight: NSLayoutConstraint!
    private let tabStrip = NSStackView()
    private var tabStripLeading: NSLayoutConstraint!
    private var tabStripWidth: NSLayoutConstraint!
    private var tabViews: [ObjectIdentifier: TabView] = [:]
    private let newTabButton = Browser.symbolButton("plus", "New Tab")
    private let backButton = Browser.symbolButton("chevron.left", "Back")
    private let forwardButton = Browser.symbolButton("chevron.right", "Forward")
    private let reloadButton = Browser.symbolButton("arrow.clockwise", "Reload")
    private let homeButton = Browser.symbolButton("house", "Home")
    private let address = NSTextField()
    private let starButton = Browser.symbolButton("star", "Bookmark This Page")
    private let extensionBar = NSStackView()
    private var extensionButtons: [String: ExtensionButton] = [:]
    private let menuButton = Browser.symbolButton("ellipsis", "Menu")
    private let bookmarksBar = BookmarksBar()
    private let progress = ProgressLine()
    private let findBar = FindBar()
    private let content = NSView()
    private let emptyView = EmptyTabView()
    private lazy var suggestions = Suggestions(field: address)
    private var typedText = ""

    init() {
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
        UserScripts.install(into: userContent)
        buildUI()
        applySettings()
        memory = MemoryManager(browser: self)
        extensions.controller.didOpenWindow(self)

        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if (note.object as? String) == "customizations" { self?.reloadCustomizations() }
                self?.applySettings()
            }
        }
        NotificationCenter.default.addObserver(forName: .bookmarksChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bookmarksBar.reload(); self?.updateToolbar() }
        }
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

    /// Re-reads user.css and UserScripts/, then reloads the current page.
    func reloadCustomizations() {
        UserScripts.install(into: userContent)
        activeTab?.webView?.reload()
    }

    private func applySettings() {
        let s = settings
        switch s.theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        chromeBlur.isHidden = !s.translucentToolbar
        chromeSolid.isHidden = s.translucentToolbar
        tabRowHeight.constant = s.tabHeight + 10
        bookmarksBar.isHidden = !s.showBookmarksBar
        homeButton.isHidden = !s.showHomeButton
        progress.color = s.accentColor
        tabViews.values.forEach { $0.removeFromSuperview() }
        tabViews.removeAll()
        rebuildTabStrip()
        updateToolbar()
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

    private func insert(_ tab: Tab, after: Tab?, select: Bool, at fixedIndex: Int? = nil) {
        let index = fixedIndex.map { min($0, tabs.count) }
            ?? after.flatMap { tabs.firstIndex(of: $0) }.map { $0 + 1 } ?? tabs.count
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
        let view: NSView
        if tab.isBlank {
            emptyView.reload { [weak self, weak tab] url in
                guard let self, let tab else { return }
                self.navigate(tab, to: url)
            }
            view = emptyView
        } else {
            view = tab.load()
        }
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
        tabProgressChanged(tab)
        if tab.isBlank { focusAddress(nil) } else { window?.makeFirstResponder(view) }
    }

    func navigate(_ tab: Tab, to url: URL) {
        let wasBlank = tab.isBlank
        tab.navigate(to: url)
        if wasBlank, tab === activeTab { showActiveTab() }
    }

    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        if tab.currentURL != nil {
            closedTabs.append((tab.currentURL, tab.title, tab.stateData, index))
            if closedTabs.count > 25 { closedTabs.removeFirst() }
        }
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

    func moveTab(_ tab: Tab, to newIndex: Int) {
        guard let old = tabs.firstIndex(of: tab) else { return }
        let target = max(0, min(newIndex, tabs.count - 1))
        guard target != old else { return }
        tabs.remove(at: old)
        tabs.insert(tab, at: target)
        extensions.controller.didMoveTab(tab, from: old, in: self)
        rebuildTabStrip()
        scheduleSave()
    }

    func tabDidChange(_ tab: Tab, _ changes: WKWebExtension.TabChangedProperties) {
        rebuildTabStrip()
        if tab === activeTab { updateToolbar() }
        if !changes.isEmpty { extensions.controller.didChangeTabProperties(changes, for: tab) }
        if changes.contains(.URL) || changes.contains(.title) { scheduleSave() }
    }

    func tabProgressChanged(_ tab: Tab) {
        guard tab === activeTab else { return }
        let webView = tab.webView
        progress.set(webView?.estimatedProgress ?? 0, loading: webView?.isLoading ?? false)
    }

    fileprivate func tabMenu(for tab: Tab) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ handler: @escaping () -> Void) {
            menu.addItem(ClosureMenuItem(title: title, handler))
        }
        add("New Tab") { [weak self] in self?.openTab(url: nil, after: tab) }
        add("Reload") { tab.webView?.reload() }
        add("Duplicate") { [weak self] in self?.openTab(url: tab.currentURL, after: tab) }
        if let url = tab.currentURL {
            add(Bookmarks.shared.contains(url) ? "Remove Bookmark" : "Bookmark Tab") {
                Bookmarks.shared.toggle(url: url, title: tab.title)
            }
        }
        menu.addItem(.separator())
        add("Close Tab") { [weak self] in self?.close(tab) }
        add("Close Other Tabs") { [weak self] in
            self?.tabs.filter { $0 !== tab }.forEach { self?.close($0) }
        }
        add("Close Tabs to the Right") { [weak self] in
            guard let self, let i = self.tabs.firstIndex(of: tab) else { return }
            self.tabs.suffix(from: i + 1).forEach { self.close($0) }
        }
        if !closedTabs.isEmpty {
            menu.addItem(.separator())
            add("Reopen Closed Tab") { [weak self] in self?.reopenClosedTab(nil) }
        }
        return menu
    }

    // MARK: Session

    private struct SavedTab: Codable { var url: String?; var title: String; var state: Data? }
    private struct Session: Codable { var tabs: [SavedTab]; var active: Int }
    private static var sessionFile: URL { Settings.dir.appendingPathComponent("session.json") }

    func restoreSession() {
        if settings.restoreSession,
           let data = try? Data(contentsOf: Self.sessionFile),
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
        suggestions.hide()
        extensions.controller.didCloseWindow(self)
    }

    func windowDidBecomeKey(_ notification: Notification) { extensions.controller.didFocusWindow(self) }
    func windowWillEnterFullScreen(_ notification: Notification) { tabStripLeading.constant = 10 }
    func windowWillExitFullScreen(_ notification: Notification) { tabStripLeading.constant = 80 }
    func windowDidResize(_ notification: Notification) { suggestions.hide() }

    // MARK: Layout

    private func buildUI() {
        let root = NSView()
        window!.contentView = root

        chromeBlur.material = .titlebar
        chromeBlur.blendingMode = .behindWindow
        chromeBlur.state = .followsWindowActiveState

        tabStrip.orientation = .horizontal
        tabStrip.distribution = .fillEqually
        tabStrip.spacing = 2
        newTabButton.action = #selector(newTab(_:))
        newTabButton.target = self
        [tabStrip, newTabButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; tabRow.addSubview($0) }
        tabRowHeight = tabRow.heightAnchor.constraint(equalToConstant: 38)
        tabStripLeading = tabStrip.leadingAnchor.constraint(equalTo: tabRow.leadingAnchor, constant: 80)
        tabStripWidth = tabStrip.widthAnchor.constraint(equalToConstant: 220)
        tabStripWidth.priority = .defaultLow
        NSLayoutConstraint.activate([
            tabRowHeight, tabStripLeading, tabStripWidth,
            tabStrip.topAnchor.constraint(equalTo: tabRow.topAnchor, constant: 6),
            tabStrip.bottomAnchor.constraint(equalTo: tabRow.bottomAnchor, constant: -4),
            newTabButton.leadingAnchor.constraint(equalTo: tabStrip.trailingAnchor, constant: 4),
            newTabButton.centerYAnchor.constraint(equalTo: tabStrip.centerYAnchor),
            newTabButton.trailingAnchor.constraint(lessThanOrEqualTo: tabRow.trailingAnchor, constant: -10),
        ])

        address.placeholderString = "Search or enter address"
        address.bezelStyle = .roundedBezel
        address.lineBreakMode = .byTruncatingTail
        address.usesSingleLineMode = true
        address.cell?.isScrollable = true
        address.font = .systemFont(ofSize: 13)
        address.delegate = self
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)

        for (button, action) in [(backButton, #selector(goBack(_:))), (forwardButton, #selector(goForward(_:))),
                                 (reloadButton, #selector(reloadPage(_:))), (homeButton, #selector(goHome(_:))),
                                 (starButton, #selector(bookmarkPage(_:))), (menuButton, #selector(showMenu(_:)))] {
            button.target = self
            button.action = action
        }
        extensionBar.orientation = .horizontal
        extensionBar.spacing = 4

        let toolbar = NSStackView(views: [backButton, forwardButton, reloadButton, homeButton, address, starButton,
                                          extensionBar, menuButton])
        toolbar.orientation = .horizontal
        toolbar.spacing = 6
        toolbar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        toolbar.heightAnchor.constraint(equalToConstant: 34).isActive = true

        bookmarksBar.open = { [weak self] url, newTab in
            guard let self else { return }
            if newTab || self.activeTab == nil { self.openTab(url: url, select: false, after: self.activeTab) }
            else if let tab = self.activeTab { self.navigate(tab, to: url) }
        }
        bookmarksBar.reload()

        let chrome = NSStackView(views: [tabRow, toolbar, bookmarksBar])
        chrome.orientation = .vertical
        chrome.alignment = .width
        chrome.spacing = 0

        let separator = ColorView { .separatorColor }

        findBar.isHidden = true
        findBar.webView = { [weak self] in self?.activeTab?.webView }
        findBar.onClose = { [weak self] in
            self?.findBar.isHidden = true
            if let webView = self?.activeTab?.webView { self?.window?.makeFirstResponder(webView) }
        }
        let body = NSStackView(views: [findBar, content])
        body.orientation = .vertical
        body.alignment = .width
        body.spacing = 0

        let views: [NSView] = [chromeSolid, chromeBlur, chrome, separator, progress, body]
        views.forEach { $0.translatesAutoresizingMaskIntoConstraints = false; root.addSubview($0) }
        NSLayoutConstraint.activate([
            chrome.topAnchor.constraint(equalTo: root.topAnchor),
            chrome.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            chrome.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            separator.topAnchor.constraint(equalTo: chrome.bottomAnchor, constant: 4),
            separator.heightAnchor.constraint(equalToConstant: 1),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            progress.bottomAnchor.constraint(equalTo: separator.bottomAnchor),
            progress.heightAnchor.constraint(equalToConstant: 2),
            progress.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            body.topAnchor.constraint(equalTo: separator.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        for bg in [chromeSolid, chromeBlur] as [NSView] {
            NSLayoutConstraint.activate([
                bg.topAnchor.constraint(equalTo: root.topAnchor),
                bg.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                bg.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                bg.bottomAnchor.constraint(equalTo: separator.topAnchor),
            ])
        }

        suggestions.onPick = { [weak self] item in self?.go(to: item.url) }
    }

    private func rebuildTabStrip() {
        let s = settings
        var seen = Set<ObjectIdentifier>()
        for (i, tab) in tabs.enumerated() {
            let key = ObjectIdentifier(tab)
            seen.insert(key)
            let view = tabViews[key] ?? {
                let v = TabView(browser: self, tab: tab)
                tabViews[key] = v
                return v
            }()
            view.configure(title: tab.title, icon: s.showFavicons ? tab.favicon : nil, selected: tab === activeTab,
                           loaded: tab.isLoaded || tab === activeTab, loading: tab.webView?.isLoading ?? false,
                           accent: s.accentColor)
            if i >= tabStrip.arrangedSubviews.count || tabStrip.arrangedSubviews[i] !== view {
                tabStrip.insertArrangedSubview(view, at: i)
            }
        }
        for (key, view) in tabViews where !seen.contains(key) {
            view.removeFromSuperview()
            tabViews[key] = nil
        }
        tabStripWidth.constant = CGFloat(tabs.count) * 220
        window?.title = activeTab?.title ?? "Pebble"
    }

    private func updateToolbar() {
        let webView = activeTab?.webView
        backButton.isEnabled = webView?.canGoBack ?? false
        forwardButton.isEnabled = webView?.canGoForward ?? false
        let loading = webView?.isLoading ?? false
        reloadButton.image = NSImage(systemSymbolName: loading ? "xmark" : "arrow.clockwise", accessibilityDescription: "Reload")
        let url = activeTab?.currentURL
        starButton.isHidden = url == nil
        let starred = Bookmarks.shared.contains(url)
        starButton.image = NSImage(systemSymbolName: starred ? "star.fill" : "star", accessibilityDescription: "Bookmark")
        starButton.contentTintColor = starred ? settings.accentColor : .secondaryLabelColor
        if address.currentEditor() == nil { address.stringValue = url?.absoluteString ?? "" }
        refreshExtensionButtons()
    }

    // MARK: Address bar

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === address else { return }
        typedText = address.stringValue
        suggestions.update(query: typedText)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === address else { return }
        suggestions.hide()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === address else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard suggestions.isVisible else { return false }
            suggestions.moveSelection(selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)
            if let item = suggestions.selected {
                address.stringValue = item.kind == .history ? item.url.absoluteString : item.title
                address.currentEditor()?.selectedRange = NSRange(location: address.stringValue.count, length: 0)
            }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            let newTab = NSEvent.modifierFlags.contains(.command)
            if suggestions.isVisible, let item = suggestions.selected { go(to: item.url, newTab: newTab) }
            else if let url = settings.resolve(address.stringValue) { go(to: url, newTab: newTab) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if suggestions.isVisible { suggestions.hide(); address.stringValue = typedText }
            else {
                address.stringValue = activeTab?.currentURL?.absoluteString ?? ""
                if let webView = activeTab?.webView { window?.makeFirstResponder(webView) }
            }
            return true
        default:
            return false
        }
    }

    private func go(to url: URL, newTab: Bool = false) {
        suggestions.hide()
        guard let tab = newTab ? openTab(url: nil, after: activeTab) : activeTab else { return }
        navigate(tab, to: url)
        address.stringValue = url.absoluteString
        if let webView = tab.webView { window?.makeFirstResponder(webView) }
    }

    // MARK: Extensions

    func setExtensionButtons(_ contexts: [WKWebExtensionContext]) {
        extensionBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        extensionButtons.removeAll()
        for context in contexts {
            let button = ExtensionButton(context: context, target: self, action: #selector(extensionClicked(_:)))
            button.menuProvider = { [weak self] in
                guard let action = context.action(for: self?.activeTab), !action.menuItems.isEmpty else { return nil }
                let menu = NSMenu()
                action.menuItems.forEach { menu.addItem($0) }
                return menu
            }
            extensionBar.addArrangedSubview(button)
            extensionButtons[context.uniqueIdentifier] = button
        }
        refreshExtensionButtons()
    }

    func refreshExtensionButtons() {
        for button in extensionButtons.values { button.refresh(for: activeTab) }
    }

    func button(for context: WKWebExtensionContext) -> NSButton? { extensionButtons[context.uniqueIdentifier] }

    @objc private func extensionClicked(_ sender: ExtensionButton) {
        sender.context.performAction(for: activeTab)
    }

    // MARK: Actions (also reached from the menu bar through the responder chain)

    @objc func newTab(_ sender: Any?) { openTab(url: nil, after: activeTab) }
    @objc func closeTab(_ sender: Any?) { if let activeTab { close(activeTab) } }
    @objc func focusAddress(_ sender: Any?) {
        window?.makeFirstResponder(address)
        address.selectText(nil)
    }
    @objc func goBack(_ sender: Any?) { activeTab?.webView?.goBack() }
    @objc func goForward(_ sender: Any?) { activeTab?.webView?.goForward() }
    @objc func goHome(_ sender: Any?) {
        if let tab = activeTab, let url = settings.resolve(settings.homePage) { navigate(tab, to: url) }
    }
    @objc func reloadPage(_ sender: Any?) {
        guard let webView = activeTab?.webView else { return }
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }
    @objc func zoomIn(_ sender: Any?) { activeTab?.webView.map { $0.pageZoom = min($0.pageZoom + 0.1, 3) } }
    @objc func zoomOut(_ sender: Any?) { activeTab?.webView.map { $0.pageZoom = max($0.pageZoom - 0.1, 0.3) } }
    @objc func zoomReset(_ sender: Any?) { activeTab?.webView?.pageZoom = settings.defaultZoom }
    @objc func nextTab(_ sender: Any?) { cycleTab(1) }
    @objc func previousTab(_ sender: Any?) { cycleTab(-1) }
    @objc func selectTabNumber(_ sender: NSMenuItem) {
        guard !tabs.isEmpty else { return }
        select(sender.tag == 9 ? tabs[tabs.count - 1] : tabs[min(sender.tag - 1, tabs.count - 1)])
    }
    @objc func duplicateTab(_ sender: Any?) { if let t = activeTab { openTab(url: t.currentURL, after: t) } }
    @objc func reopenClosedTab(_ sender: Any?) {
        guard let closed = closedTabs.popLast() else { return }
        let tab = Tab(browser: self, url: closed.url, title: closed.title, state: closed.state)
        insert(tab, after: nil, select: true, at: closed.index)
    }
    @objc func findInPage(_ sender: Any?) {
        guard activeTab?.webView != nil else { return }
        findBar.isHidden = false
        findBar.focus()
    }
    @objc func findNext(_ sender: Any?) { findBar.isHidden ? findInPage(nil) : findBar.findNext() }
    @objc func findPrevious(_ sender: Any?) { findBar.isHidden ? findInPage(nil) : findBar.findPrevious() }
    @objc func bookmarkPage(_ sender: Any?) {
        guard let tab = activeTab, let url = tab.currentURL else { return }
        Bookmarks.shared.toggle(url: url, title: tab.title)
    }
    @objc func toggleBookmarksBar(_ sender: Any?) { SettingsStore.shared.settings.showBookmarksBar.toggle() }
    @objc func showSettings(_ sender: Any?) {
        SettingsWindow.show(extensions: extensions.contexts.map { $0.webExtension.displayName ?? $0.uniqueIdentifier })
    }
    @objc func openURLFromMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        if let tab = activeTab { navigate(tab, to: url) } else { openTab(url: url) }
    }
    @objc func openPebbleFolder(_ sender: Any?) { NSWorkspace.shared.open(Settings.dir) }
    @objc func reloadCustomizationsAction(_ sender: Any?) { reloadCustomizations() }

    @objc private func showMenu(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, _ handler: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, handler)
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = mods
            menu.addItem(item)
        }
        add("New Tab", "t") { [weak self] in self?.newTab(nil) }
        add("Reopen Closed Tab", "t", [.command, .shift]) { [weak self] in self?.reopenClosedTab(nil) }
        menu.addItem(.separator())
        add(settings.showBookmarksBar ? "Hide Bookmarks Bar" : "Show Bookmarks Bar", "b", [.command, .shift]) { [weak self] in
            self?.toggleBookmarksBar(nil)
        }
        add("Find in Page…", "f") { [weak self] in self?.findInPage(nil) }
        let zoom = Int(((activeTab?.webView.map { Double($0.pageZoom) } ?? settings.defaultZoom) * 100).rounded())
        add("Zoom: \(zoom)%  (⌘+ / ⌘−)") { [weak self] in self?.zoomReset(nil) }
        menu.addItem(.separator())
        let history = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        history.submenu = MainMenu.historyMenu()
        menu.addItem(history)
        menu.addItem(.separator())
        add("Settings…", ",") { [weak self] in self?.showSettings(nil) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func cycleTab(_ step: Int) {
        guard let tab = activeTab, let i = tabs.firstIndex(of: tab), tabs.count > 1 else { return }
        select(tabs[(i + step + tabs.count) % tabs.count])
    }

    fileprivate static func symbolButton(_ symbol: String, _ label: String) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: nil, action: nil)
        button.isBordered = false
        button.toolTip = label
        button.contentTintColor = .secondaryLabelColor
        button.widthAnchor.constraint(equalToConstant: 26).isActive = true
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

// MARK: - Views

/// A view filled with a colour that follows light/dark mode.
final class ColorView: NSView {
    private let color: () -> NSColor
    init(_ color: @escaping () -> NSColor) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = color().cgColor }
}

/// One tab: site icon, title, close button on hover. Drag to reorder, right-click for options.
@MainActor
final class TabView: NSView {
    private weak var browser: Browser?
    private weak var tab: Tab?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let accentBar = ColorView { .clear }
    private var selected = false
    private var hovering = false { didSet { updateClose(); needsDisplay = true } }
    private var accent: NSColor = .systemBlue

    init(browser: Browser, tab: Tab) {
        self.browser = browser
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8

        icon.imageScaling = .scaleProportionallyDown
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
        closeButton.isBordered = false
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)

        let stack = NSStackView(views: [icon, label, closeButton])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 6)
        [stack, accentBar].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 14),
            closeButton.heightAnchor.constraint(equalToConstant: 14),
            accentBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            accentBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            accentBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            accentBar.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(title: String, icon image: NSImage?, selected: Bool, loaded: Bool, loading: Bool, accent: NSColor) {
        self.selected = selected
        self.accent = accent
        label.stringValue = title
        toolTip = title
        label.textColor = loaded ? .labelColor : .secondaryLabelColor   // grey = unloaded, using no memory
        if loading {
            icon.image = NSImage(systemSymbolName: "circle.dotted", accessibilityDescription: "Loading")
            icon.contentTintColor = accent
        } else {
            icon.image = image ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
        }
        accentBar.isHidden = !selected
        accentBar.layer?.backgroundColor = accent.cgColor
        updateClose()
        needsDisplay = true
    }

    private func updateClose() { closeButton.alphaValue = (selected || hovering) ? 1 : 0 }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let alpha: CGFloat = selected ? 0.13 : (hovering ? 0.07 : 0)
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        accentBar.layer?.backgroundColor = accent.cgColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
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

/// Bookmarks bar. Bookmarks that don't fit go in the » menu.
@MainActor
final class BookmarksBar: NSView {
    var open: ((URL, Bool) -> Void)?
    private let stack = NSStackView()
    private let overflow = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        overflow.image = NSImage(systemSymbolName: "chevron.right.2", accessibilityDescription: "More Bookmarks")
        overflow.isBordered = false
        overflow.contentTintColor = .secondaryLabelColor
        overflow.target = self
        overflow.action = #selector(showOverflow)
        [stack, overflow].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: overflow.leadingAnchor, constant: -4),
            overflow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            overflow.centerYAnchor.constraint(equalTo: centerYAnchor),
            overflow.widthAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func reload() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let items = Bookmarks.shared.items
        overflow.isHidden = items.isEmpty
        if items.isEmpty {
            let hint = NSTextField(labelWithString: "Press ⌘D or click ☆ to add bookmarks here")
            hint.font = .systemFont(ofSize: 11)
            hint.textColor = .tertiaryLabelColor
            stack.addArrangedSubview(hint)
            return
        }
        for (i, bookmark) in items.enumerated() {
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
            let item = ClosureMenuItem(title: bookmark.title) { [weak self] in self?.open?(url, false) }
            item.image = Favicons.cached(for: url)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: overflow.bounds.height + 4), in: overflow)
    }
}

@MainActor
private final class BookmarkButton: NSButton {
    var open: ((Bool) -> Void)?
    private let url: URL

    init(title: String, url: URL) {
        self.url = url
        super.init(frame: .zero)
        self.title = title
        image = Favicons.cached(for: url) ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        imagePosition = .imageLeading
        imageScaling = .scaleProportionallyDown
        isBordered = false
        font = .systemFont(ofSize: 12)
        contentTintColor = .labelColor
        lineBreakMode = .byTruncatingTail
        toolTip = url.absoluteString
        target = self
        action = #selector(clicked)
        widthAnchor.constraint(lessThanOrEqualToConstant: 160).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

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

/// An extension's toolbar button: its icon at a crisp 16pt, plus its badge text.
@MainActor
final class ExtensionButton: NSButton {
    let context: WKWebExtensionContext
    var menuProvider: (() -> NSMenu?)?
    private let badge = NSTextField(labelWithString: "")

    init(context: WKWebExtensionContext, target: AnyObject, action: Selector) {
        self.context = context
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        imageScaling = .scaleProportionallyDown
        toolTip = context.webExtension.displayName
        badge.font = .systemFont(ofSize: 8, weight: .bold)
        badge.textColor = .white
        badge.drawsBackground = true
        badge.backgroundColor = .systemGray
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 3
        badge.layer?.masksToBounds = true
        badge.isHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 26),
            heightAnchor.constraint(equalToConstant: 22),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 1),
            badge.bottomAnchor.constraint(equalTo: bottomAnchor, constant: 1),
            badge.heightAnchor.constraint(equalToConstant: 10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func refresh(for tab: Tab?) {
        let size = NSSize(width: 16, height: 16)
        let action = context.action(for: tab)
        let image = action?.icon(for: size) ?? context.webExtension.actionIcon(for: size) ?? context.webExtension.icon(for: size)
        let sized = (image?.copy() as? NSImage) ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
        sized?.size = size
        self.image = sized
        let text = action?.badgeText ?? ""
        badge.stringValue = " \(text) "
        badge.isHidden = text.isEmpty
        if let label = action?.label, !label.isEmpty { toolTip = label }
        alphaValue = (action?.isEnabled ?? true) ? 1 : 0.5
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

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

/// The new-tab page: your most visited sites. Native, so it uses no page process.
@MainActor
final class EmptyTabView: NSView {
    private let grid = NSStackView()
    private var open: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let label = NSTextField(labelWithString: "Pebble")
        label.font = .systemFont(ofSize: 44, weight: .semibold)
        label.textColor = .tertiaryLabelColor
        grid.orientation = .horizontal
        grid.spacing = 14
        let column = NSStackView(views: [label, grid])
        column.orientation = .vertical
        column.spacing = 28
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        column.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
        column.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -60).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func reload(open: @escaping (URL) -> Void) {
        self.open = open
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for site in History.shared.topSites(limit: 8) {
            guard let url = URL(string: site.url) else { continue }
            let tile = NSButton(title: site.title.isEmpty ? (url.host() ?? site.url) : site.title,
                                image: Favicons.cached(for: url) ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)!,
                                target: self, action: #selector(tileClicked(_:)))
            tile.imagePosition = .imageAbove
            tile.bezelStyle = .flexiblePush
            tile.lineBreakMode = .byTruncatingTail
            tile.font = .systemFont(ofSize: 11)
            tile.toolTip = url.absoluteString
            tile.identifier = NSUserInterfaceItemIdentifier(url.absoluteString)
            tile.widthAnchor.constraint(equalToConstant: 96).isActive = true
            tile.heightAnchor.constraint(equalToConstant: 72).isActive = true
            grid.addArrangedSubview(tile)
        }
    }

    @objc private func tileClicked(_ sender: NSButton) {
        if let s = sender.identifier?.rawValue, let url = URL(string: s) { open?(url) }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func run() { handler() }
}
