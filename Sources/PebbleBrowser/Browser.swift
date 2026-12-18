import AppKit
import WebKit

/// The browser window: chrome (tabs, toolbar, bookmarks, find) above a page card.
@MainActor
final class Browser: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    var settings: Settings { SettingsStore.shared.settings }
    private(set) var tabs: [Tab] = []
    private(set) weak var activeTab: Tab?
    private let userContent = WKUserContentController()
    private var memory: MemoryManager!
    private var saveWork: DispatchWorkItem?
    private var closedTabs: [(url: URL?, title: String, state: Data?, index: Int)] = []

    private let root = RootView()
    private var chrome: ChromeView { root.chrome }
    private var card: CardView { root.card }
    private var tabViews: [ObjectIdentifier: TabView] = [:]
    private let backButton = ToolbarButton(symbol: "arrow.left", label: "Back (⌘[)")
    private let forwardButton = ToolbarButton(symbol: "arrow.right", label: "Forward (⌘])")
    private let reloadButton = ToolbarButton(symbol: "arrow.clockwise", label: "Reload (⌘R)")
    private let homeButton = ToolbarButton(symbol: "house", label: "Home")
    private let menuButton = ToolbarButton(symbol: "line.3.horizontal", label: "Menu")
    private let lookButton = ToolbarButton(symbol: "paintpalette", label: "Pebble Look")
    private var addressBar: AddressBar { chrome.address }
    private var address: AddressField { chrome.address.field }
    private var findBar: FindBar { chrome.findBar }
    private let newTabView = NewTabView()
    private lazy var suggestions = Suggestions(field: addressBar)
    private var typedText = ""
    private var mouseMonitor: Any?
    private var hideWork: DispatchWorkItem?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 620, height: 360)
        window.tabbingMode = .disallowed
        window.acceptsMouseMovedEvents = true
        super.init(window: window)
        window.delegate = self
        window.contentView = root
        if !window.setFrameUsingName("PebbleBrowserMain") { window.center() }
        window.setFrameAutosaveName("PebbleBrowserMain")
        UserScripts.install(into: userContent)
        wireUp()
        applySettings()
        memory = MemoryManager(browser: self)

        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if (note.object as? String) == "customizations" { self?.reloadCustomizations() }
                self?.applySettings()
            }
        }
        NotificationCenter.default.addObserver(forName: .bookmarksChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.chrome.bookmarks.reload(); self?.applySettings() }
        }
        // Auto-hide toolbar: show it when the mouse reaches the top edge.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.trackAutoHide() }
            return event
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func webViewConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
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

    /// Applies every look setting. Called at start and after any settings change.
    private func applySettings() {
        let s = settings
        switch s.mode {
        case .auto: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        let system = s.windowButtons == .system
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(kind)?.isHidden = !system
        }
        chrome.configure(s, bookmarksVisible: bookmarksBarWanted)
        card.flush = s.flushPage
        homeButton.isHidden = !s.showHomeButton
        addressBar.centered = s.centerURL
        addressBar.restyle()
        tabViews.values.forEach { $0.removeFromSuperview() }
        tabViews.removeAll()
        rebuildTabStrip(animated: false)
        updateToolbar()
        root.autoHide = s.layout == .autoHide
        root.restyleAll()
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
        if select { self.select(tab) } else { rebuildTabStrip() }
        scheduleSave()
    }

    func select(_ tab: Tab) {
        if tab === activeTab, card.page != nil { return }
        let previous = activeTab
        previous?.lastActive = Date()
        activeTab = tab
        tab.lastActive = Date()
        showActiveTab()
        memory.enforceCap()
        scheduleSave()
    }

    /// The bookmarks bar has its own switch for the New Tab page and for web pages.
    private var bookmarksBarWanted: Bool {
        guard !chrome.bookmarks.isEmpty else { return false }
        return (activeTab?.isBlank ?? true) ? settings.bookmarksOnNewTab : settings.showBookmarksBar
    }

    private func showActiveTab() {
        guard let tab = activeTab else { return }
        chrome.setBookmarksVisible(bookmarksBarWanted)
        chrome.showFind = false
        let view: NSView
        if tab.isBlank {
            newTabView.reload { [weak self, weak tab] url in
                guard let self, let tab else { return }
                self.navigate(tab, to: url)
            }
            view = newTabView
        } else {
            view = tab.load()
        }
        card.show(view)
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
        rebuildTabStrip()
        scheduleSave()
    }

    func tabDidChange(_ tab: Tab, _ changes: TabChange) {
        rebuildTabStrip()
        if tab === activeTab { updateToolbar() }
        if changes.contains(.url) || changes.contains(.title) { scheduleSave() }
    }

    func tabProgressChanged(_ tab: Tab) {
        guard tab === activeTab else { return }
        let webView = tab.webView
        card.progress.set(webView?.estimatedProgress ?? 0, loading: webView?.isLoading ?? false)
    }

    func tabMenu(for tab: Tab) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ handler: @escaping () -> Void) { menu.addItem(ClosureMenuItem(title: title, handler)) }
        add("New Tab to the Right") { [weak self] in self?.openTab(url: nil, after: tab) }
        menu.addItem(.separator())
        add("Reload") { tab.webView?.reload() }
        add("Duplicate") { [weak self] in self?.openTab(url: tab.currentURL, after: tab) }
        if let url = tab.currentURL {
            add(Bookmarks.shared.contains(url) ? "Remove Bookmark" : "Bookmark Tab") {
                Bookmarks.shared.toggle(url: url, title: tab.title)
            }
            add("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        menu.addItem(.separator())
        add("Close Tab") { [weak self] in self?.close(tab) }
        add("Close Other Tabs") { [weak self] in self?.tabs.filter { $0 !== tab }.forEach { self?.close($0) } }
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
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { chrome.fullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { chrome.fullScreen = false }
    func windowDidResize(_ notification: Notification) { suggestions.hide() }

    // MARK: Layout

    private func wireUp() {
        chrome.navButtons = [backButton, forwardButton, reloadButton, homeButton]
        for (button, action) in [(backButton, #selector(goBack(_:))), (forwardButton, #selector(goForward(_:))),
                                 (reloadButton, #selector(reloadPage(_:))), (homeButton, #selector(goHome(_:))),
                                 (menuButton, #selector(showMenu(_:))), (lookButton, #selector(showLook(_:)))] {
            button.target = self
            button.action = action
        }
        chrome.endButtons = [lookButton, menuButton]
        chrome.tabStrip.newTabButton.target = self
        chrome.tabStrip.newTabButton.action = #selector(newTab(_:))
        address.delegate = self
        addressBar.star.target = self
        addressBar.star.action = #selector(bookmarkPage(_:))
        backButton.menuProvider = { [weak self] in self?.historyMenu(back: true) }
        forwardButton.menuProvider = { [weak self] in self?.historyMenu(back: false) }

        chrome.bookmarks.open = { [weak self] url, newTab in
            guard let self else { return }
            if newTab || self.activeTab == nil { self.openTab(url: url, select: false, after: self.activeTab) }
            else if let tab = self.activeTab { self.navigate(tab, to: url) }
        }
        chrome.bookmarks.reload()

        findBar.webView = { [weak self] in self?.activeTab?.webView }
        findBar.onClose = { [weak self] in
            guard let self else { return }
            self.chrome.showFind = false
            self.root.needsLayout = true
            if let webView = self.activeTab?.webView { self.window?.makeFirstResponder(webView) }
        }
        newTabView.onSubmit = { [weak self] text in
            guard let self, let url = self.settings.resolve(text) else { return }
            self.go(to: url)
        }
        suggestions.onPick = { [weak self] item in self?.go(to: item.url) }
    }

    private func rebuildTabStrip(animated: Bool = false) {
        let s = settings
        let views: [TabView] = tabs.map { tab in
            let key = ObjectIdentifier(tab)
            let view = tabViews[key] ?? TabView(browser: self, tab: tab)
            tabViews[key] = view
            view.joinsBelow = s.layout != .tabsBelow
            view.configure(title: tab.title, icon: s.showFavicons ? tab.favicon : nil, selected: tab === activeTab,
                           loaded: tab.isLoaded || tab === activeTab, loading: tab.webView?.isLoading ?? false, settings: s)
            return view
        }
        let alive = Set(tabs.map(ObjectIdentifier.init))
        for key in tabViews.keys where !alive.contains(key) { tabViews[key] = nil }
        chrome.tabStrip.setTabs(views, animated: animated)
        window?.title = activeTab?.title ?? "Pebble"
    }

    private func updateToolbar() {
        let webView = activeTab?.webView
        let canBack = webView?.canGoBack ?? false, canForward = webView?.canGoForward ?? false
        backButton.isEnabled = canBack
        forwardButton.isEnabled = canForward
        let hideNav = settings.hideDisabledNav
        if backButton.isHidden != (hideNav && !canBack) || forwardButton.isHidden != (hideNav && !canForward) {
            backButton.isHidden = hideNav && !canBack
            forwardButton.isHidden = hideNav && !canForward
            chrome.needsLayout = true
        }
        reloadButton.setSymbol((webView?.isLoading ?? false) ? "xmark" : "arrow.clockwise")
        reloadButton.isEnabled = webView != nil
        let url = activeTab?.currentURL
        addressBar.url = url
        let starWasHidden = addressBar.star.isHidden
        addressBar.star.isHidden = url == nil
        if starWasHidden != addressBar.star.isHidden { addressBar.needsLayout = true }
        let starred = Bookmarks.shared.contains(url)
        addressBar.star.setSymbol(starred ? "star.fill" : "star", tint: starred ? Look.accent : Look.fgSecondary)
        addressBar.star.toolTip = starred ? "Remove Bookmark" : "Bookmark This Page (⌘D)"
    }

    // MARK: Auto-hide

    private func trackAutoHide() {
        guard settings.layout == .autoHide, let window else { return }
        let y = window.mouseLocationOutsideOfEventStream.y
        let fromTop = root.bounds.height - y
        if !root.revealed {
            if fromTop >= 0 && fromTop < 10 { setRevealed(true) }
        } else if fromTop > chrome.totalHeight + 36 && !addressBar.focused && !suggestions.isVisible {
            if hideWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.setRevealed(false); self?.hideWork = nil }
                }
                hideWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
            }
        } else {
            hideWork?.cancel()
            hideWork = nil
        }
    }

    private func setRevealed(_ on: Bool) {
        guard root.revealed != on else { return }
        root.revealed = on
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.allowsImplicitAnimation = true
            root.layoutSubtreeIfNeeded()
        }
    }

    private func historyMenu(back: Bool) -> NSMenu? {
        guard let webView = activeTab?.webView else { return nil }
        let items = back ? Array(webView.backForwardList.backList.reversed()) : webView.backForwardList.forwardList
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        for item in items.prefix(20) {
            let title = item.title?.isEmpty == false ? item.title! : AddressBar.short(item.url)
            menu.addItem(ClosureMenuItem(title: String(title.prefix(60)),
                                         image: Icons.fit(Favicons.cached(for: item.url)) ?? Icons.symbol("globe")) {
                webView.go(to: item)
            })
        }
        return menu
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
        addressBar.setFocused(false)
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
            else if let webView = activeTab?.webView { window?.makeFirstResponder(webView) }
            return true
        default:
            return false
        }
    }

    private func go(to url: URL, newTab: Bool = false) {
        suggestions.hide()
        guard let tab = newTab ? openTab(url: nil, after: activeTab) : activeTab else { return }
        navigate(tab, to: url)
        if let webView = tab.webView { window?.makeFirstResponder(webView) }
        updateToolbar()
    }

    // MARK: Actions (also reached from the menu bar through the responder chain)

    @objc func newTab(_ sender: Any?) { openTab(url: nil, after: activeTab) }
    @objc func closeTab(_ sender: Any?) { if let activeTab { close(activeTab) } }
    @objc func focusAddress(_ sender: Any?) { window?.makeFirstResponder(address) }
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
        chrome.showFind = true
        root.layoutSubtreeIfNeeded()
        findBar.focus()
    }
    @objc func findNext(_ sender: Any?) { !chrome.showFind ? findInPage(nil) : findBar.findNext() }
    @objc func findPrevious(_ sender: Any?) { !chrome.showFind ? findInPage(nil) : findBar.findPrevious() }
    @objc func bookmarkPage(_ sender: Any?) {
        guard let tab = activeTab, let url = tab.currentURL else { return }
        Bookmarks.shared.toggle(url: url, title: tab.title)
    }
    @objc func toggleBookmarksBar(_ sender: Any?) { SettingsStore.shared.settings.showBookmarksBar.toggle() }
    @objc func showBookmarksSettings(_ sender: Any?) { SettingsWindow.show(.bookmarks) }
    @objc func showSettings(_ sender: Any?) {
        SettingsWindow.show(.general)
    }
    @objc func openURLFromMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        if let tab = activeTab { navigate(tab, to: url) } else { openTab(url: url) }
    }
    @objc func openPebbleFolder(_ sender: Any?) { NSWorkspace.shared.open(Settings.dir) }
    @objc func reloadCustomizationsAction(_ sender: Any?) { reloadCustomizations() }

    @objc private func showLook(_ sender: NSButton) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = QuickLookController {
            popover.performClose(nil)
            SettingsWindow.show(.appearance)
        }
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func showMenu(_ sender: NSButton) {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                 _ handler: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, image: symbol.map { Icons.symbol($0) }, handler)
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = mods
            menu.addItem(item)
        }
        add("New Tab", "plus.square.on.square", "t") { [weak self] in self?.newTab(nil) }
        add("Reopen Closed Tab", "arrow.uturn.backward", "t", [.command, .shift]) { [weak self] in self?.reopenClosedTab(nil) }
        menu.addItem(.separator())
        let history = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        history.image = Icons.symbol("clock")
        history.submenu = MainMenu.historyMenu()
        menu.addItem(history)
        add("Bookmarks", "bookmark") { SettingsWindow.show(.bookmarks) }
        add(settings.showBookmarksBar ? "Hide Bookmarks Bar" : "Show Bookmarks Bar", "menubar.rectangle", "b", [.command, .shift]) {
            [weak self] in self?.toggleBookmarksBar(nil)
        }
        menu.addItem(.separator())
        add("Find in Page…", "doc.text.magnifyingglass", "f") { [weak self] in self?.findInPage(nil) }
        let zoom = Int(((activeTab?.webView.map { Double($0.pageZoom) } ?? settings.defaultZoom) * 100).rounded())
        add("Zoom \(zoom)% — Reset", "plus.magnifyingglass") { [weak self] in self?.zoomReset(nil) }
        menu.addItem(.separator())
        add("Settings", "gearshape", ",") { SettingsWindow.show(.general) }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func cycleTab(_ step: Int) {
        guard let tab = activeTab, let i = tabs.firstIndex(of: tab), tabs.count > 1 else { return }
        select(tabs[(i + step + tabs.count) % tabs.count])
    }
}

/// What changed on a tab, so the window only redraws what it must.
struct TabChange: OptionSet {
    let rawValue: Int
    static let title = TabChange(rawValue: 1)
    static let url = TabChange(rawValue: 2)
    static let loading = TabChange(rawValue: 4)
}
