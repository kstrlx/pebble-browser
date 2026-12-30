import AppKit
import SwiftUI
import WebKit

/// The browser window: chrome (tabs, toolbar, bookmarks, find) above a page card.
@MainActor
final class Browser: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, WKScriptMessageHandler {
    /// The full desktop Safari user agent every tab sends (Safari's version follows macOS 26 and later).
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) " + safariToken
    static let safariToken: String = {
        let major = max(ProcessInfo.processInfo.operatingSystemVersion.majorVersion, 26)
        return "Version/\(major).0 Safari/605.1.15"
    }()

    /// Every open browser window, oldest first.
    private(set) static var all: [Browser] = []
    /// The browser window used last (for menu commands, links from other apps and extensions).
    static var focused: Browser? { lastFocused ?? all.last }
    private static weak var lastFocused: Browser?

    var settings: Settings { SettingsStore.shared.settings }
    /// Private windows keep no history, cookies or site data after they close.
    let isPrivate: Bool
    /// Extensions never see private windows or their tabs.
    private var ext: WKWebExtensionController? { isPrivate ? nil : extensions.controller }
    private lazy var privateStore = WKWebsiteDataStore.nonPersistent()
    private let privateBadge = ToolbarButton(symbol: "eye.slash", label: "Private window: no history or cookies are kept")
    private(set) var tabs: [Tab] = []
    private(set) weak var activeTab: Tab?
    private let userContent = WKUserContentController()
    /// The default zoom in use, so a change can be applied to open pages.
    private var appliedZoom: Double?
    private var closedTabs: [(url: URL?, title: String, state: Data?, index: Int)] = []

    private let root = RootView()
    private var chrome: ChromeView { root.chrome }
    private var card: CardView { root.card }
    private var tabViews: [ObjectIdentifier: TabView] = [:]
    private let backButton = ToolbarButton(symbol: "arrow.left", label: "Back (⌘[)")
    private let forwardButton = ToolbarButton(symbol: "arrow.right", label: "Forward (⌘])")
    private let reloadButton = ToolbarButton(symbol: "arrow.clockwise", label: "Reload (⌘R)")
    private let homeButton = ToolbarButton(symbol: "house", label: "Home")
    let extensions = ExtensionHost.shared
    private var extensionButtons: [String: ExtensionButton] = [:]
    private let extensionsButton = ToolbarButton(symbol: "puzzlepiece.extension", label: "Extensions")
    private let menuButton = ToolbarButton(symbol: "line.3.horizontal", label: "Menu")
    private let downloadsButton = ToolbarButton(symbol: "arrow.down.circle", label: "Downloads")
    private var downloadCount = 0
    private var addressBar: AddressBar { chrome.address }
    private var address: AddressField { chrome.address.field }
    private var findBar: FindBar { chrome.findBar }
    private let newTabView = NewTabView()
    private lazy var suggestions = Suggestions(field: addressBar)
    private var typedText = ""
    private var mouseMonitor: Any?
    private var hideWork: DispatchWorkItem?

    init(private isPrivate: Bool = false) {
        self.isPrivate = isPrivate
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
        if let other = Browser.focused?.window {
            // Extra windows open offset from the current one.
            window.setFrame(other.frame, display: false)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: other.frame.minX, y: other.frame.maxY)))
        } else {
            if !window.setFrameUsingName("PebbleBrowserMain") { window.center() }
            window.setFrameAutosaveName("PebbleBrowserMain")
        }
        Browser.all.append(self)
        Browser.lastFocused = self
        UserScripts.install(into: userContent)
        userContent.add(WeakScriptHandler(self), name: "pebble")
        wireUp()
        applySettings()
        MemoryManager.shared.start()
        ext?.didOpenWindow(self)

        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if (note.object as? String) == "customizations" { self?.reloadCustomizations() }
                self?.applySettings()
            }
        }
        NotificationCenter.default.addObserver(forName: .downloadsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.downloadsChanged() }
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
        config.websiteDataStore = isPrivate ? privateStore : .default()
        config.userContentController = userContent
        if !isPrivate { config.webExtensionController = extensions.controller }
        config.mediaTypesRequiringUserActionForPlayback = settings.blockAutoplay ? .all : []
        config.preferences.isElementFullscreenEnabled = true
        // Without a Safari version token some sites (Google included) serve fallback pages.
        config.applicationNameForUserAgent = Browser.safariToken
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
        root.setSidebar(width: s.verticalTabs ? CGFloat(s.verticalTabsWidth) : nil)
        homeButton.isHidden = !s.showHomeButton
        addressBar.centered = s.centerURL
        addressBar.restyle()
        tabViews.values.forEach { $0.removeFromSuperview() }
        tabViews.removeAll()
        rebuildTabStrip(animated: false)
        setExtensionButtons()
        updateToolbar()
        root.autoHide = s.layout == .autoHide
        root.restyleAll()
        newTabView.refresh()
        if let appliedZoom, appliedZoom != s.defaultZoom {
            // Open pages follow the new default, except sites with their own zoom.
            for tab in tabs { tab.webView?.pageZoom = SiteZoom.level(for: tab.currentURL) }
        }
        appliedZoom = s.defaultZoom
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
        let raw = fixedIndex.map { min($0, tabs.count) }
            ?? after.flatMap { tabs.firstIndex(of: $0) }.map { $0 + 1 } ?? tabs.count
        // Pinned tabs stay together at the start.
        let pinnedCount = tabs.filter(\.isPinned).count
        let index = tab.isPinned ? min(raw, pinnedCount) : max(raw, pinnedCount)
        tabs.insert(tab, at: index)
        ext?.didOpenTab(tab)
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
        ext?.didActivateTab(tab, previousActiveTab: previous)
        MemoryManager.shared.enforceCap()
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
        ext?.didCloseTab(tab, windowIsClosing: false)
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
        let pinnedCount = tabs.filter(\.isPinned).count
        // Pinned and unpinned tabs each move only within their own group.
        let target = tab.isPinned ? max(0, min(newIndex, pinnedCount - 1)) : max(pinnedCount, min(newIndex, tabs.count - 1))
        guard target != old else { return }
        tabs.remove(at: old)
        tabs.insert(tab, at: target)
        ext?.didMoveTab(tab, from: old, in: self)
        rebuildTabStrip()
        scheduleSave()
    }

    func tabDidChange(_ tab: Tab, _ changes: WKWebExtension.TabChangedProperties) {
        rebuildTabStrip()
        if tab === activeTab { updateToolbar() }
        if !changes.isEmpty { ext?.didChangeTabProperties(changes, for: tab) }
        if changes.contains(.URL) || changes.contains(.title) { scheduleSave() }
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
            if CleanLink.clean(url) != url {
                add("Copy Clean Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(CleanLink.clean(url).absoluteString, forType: .string)
                }
            }
        }
        menu.addItem(.separator())
        add(tab.isPinned ? "Unpin Tab" : "Pin Tab") { [weak self] in self?.togglePin(tab) }
        if tab.webView != nil {
            add(tab.isMuted ? "Unmute Tab" : "Mute Tab") { tab.toggleMute() }
        }
        if tab.isLoaded, tab !== activeTab {
            add("Put Tab to Sleep") { [weak self] in tab.unload(); self?.tabDidChange(tab, []) }
        }
        menu.addItem(.separator())
        add(settings.verticalTabs ? "Show Tabs Along the Top" : "Show Tabs Vertically") {
            SettingsStore.shared.settings.verticalTabs.toggle()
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

    struct SavedTab: Codable { var url: String?; var title: String; var state: Data?; var pinned: Bool? }
    struct Session: Codable { var tabs: [SavedTab]; var active: Int }
    private struct SessionFile: Codable { var windows: [Session] }
    private static var sessionFile: URL { Settings.dir.appendingPathComponent("session.json") }
    private static var saveWork: DispatchWorkItem?

    /// The windows saved last time (older single-window files load as one window).
    static func savedSessions() -> [Session] {
        guard let data = try? Data(contentsOf: sessionFile) else { return [] }
        if let file = try? JSONDecoder().decode(SessionFile.self, from: data) { return file.windows.filter { !$0.tabs.isEmpty } }
        if let one = try? JSONDecoder().decode(Session.self, from: data), !one.tabs.isEmpty { return [one] }
        return []
    }

    /// Fills this window from a saved session, or opens the home page.
    func restore(_ session: Session?) {
        guard let session, !session.tabs.isEmpty else {
            openTab(url: settings.resolve(settings.homePage))
            return
        }
        for saved in session.tabs {
            let tab = Tab(browser: self, url: saved.url.flatMap(URL.init(string:)), title: saved.title, state: saved.state)
            tab.isPinned = saved.pinned ?? false
            tabs.append(tab)
            ext?.didOpenTab(tab)
        }
        // Only the active tab loads now; the rest load when clicked.
        select(tabs[min(max(session.active, 0), tabs.count - 1)])
    }

    private var snapshot: Session {
        Session(tabs: tabs.map { SavedTab(url: $0.currentURL?.absoluteString, title: $0.title, state: $0.stateData,
                                          pinned: $0.isPinned ? true : nil) },
                active: activeTab.flatMap { tabs.firstIndex(of: $0) } ?? 0)
    }

    /// Saves every open window's tabs.
    static func saveAll() {
        saveWork?.cancel()
        // With every window closed there's nothing to save: keep the tabs saved when the last one closed.
        guard all.contains(where: { !$0.isPrivate }) else { return }
        let file = SessionFile(windows: all.filter { !$0.isPrivate }.map(\.snapshot).filter { !$0.tabs.isEmpty })
        if let data = try? JSONEncoder().encode(file) { try? data.write(to: sessionFile, options: .atomic) }
    }

    func saveSession() { Browser.saveAll() }

    private func scheduleSave() {
        Browser.saveWork?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { Browser.saveAll() } }
        Browser.saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func windowWillClose(_ notification: Notification) {
        // Closing one of several windows drops its tabs; closing the last keeps them for next launch.
        if Browser.all.filter({ !$0.isPrivate }).count > 1 || isPrivate {
            Browser.all.removeAll { $0 === self }
            Browser.saveAll()
        } else {
            Browser.saveAll()
            Browser.all.removeAll { $0 === self }
        }
        if Browser.lastFocused === self { Browser.lastFocused = nil }
        tabs.forEach { $0.unload() }
        userContent.removeScriptMessageHandler(forName: "pebble")
        suggestions.hide()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        ext?.didCloseWindow(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Browser.lastFocused = self
        ext?.didFocusWindow(self)
    }
    func windowDidEnterFullScreen(_ notification: Notification) { chrome.fullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) {
        chrome.fullScreen = false
        chrome.alignSystemButtons()
    }
    func windowDidResize(_ notification: Notification) {
        suggestions.hide()
        chrome.alignSystemButtons()
    }

    // MARK: Layout

    private func wireUp() {
        chrome.navButtons = [backButton, forwardButton, reloadButton, homeButton]
        for (button, action) in [(backButton, #selector(goBack(_:))), (forwardButton, #selector(goForward(_:))),
                                 (reloadButton, #selector(reloadPage(_:))), (homeButton, #selector(goHome(_:))),
                                 (menuButton, #selector(showMenu(_:))),
                                 (extensionsButton, #selector(showExtensionsMenu(_:))),
                                 (downloadsButton, #selector(showDownloads(_:)))] {
            button.target = self
            button.action = action
        }
        downloadsButton.isHidden = Downloads.shared.items.isEmpty
        privateBadge.isHidden = !isPrivate
        privateBadge.isEnabled = true
        privateBadge.contentTintColor = .systemPurple
        chrome.endButtons = [privateBadge, downloadsButton, extensionsButton, menuButton]
        chrome.tabStrip.newTabButton.target = self
        chrome.tabStrip.newTabButton.action = #selector(newTab(_:))
        address.delegate = self
        addressBar.star.target = self
        addressBar.star.action = #selector(bookmarkPage(_:))
        backButton.menuProvider = { [weak self] in self?.historyMenu(back: true) }
        forwardButton.menuProvider = { [weak self] in self?.historyMenu(back: false) }

        root.sidebar.onResize = { [weak self] width, done in
            self?.root.sidebarWidth = width
            if done { SettingsStore.shared.settings.verticalTabsWidth = Double(width) }
        }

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
        suggestions.onPick = { [weak self] item in self?.pick(item, newTab: false) }
        address.onPasteAndGo = { [weak self] text in
            guard let self, let url = self.settings.resolve(text) else { return }
            self.go(to: url)
        }
    }

    private func rebuildTabStrip(animated: Bool = true) {
        let s = settings
        let views: [TabView] = tabs.map { tab in
            let key = ObjectIdentifier(tab)
            let view = tabViews[key] ?? TabView(browser: self, tab: tab)
            tabViews[key] = view
            view.joinsBelow = s.layout != .tabsBelow
            view.configure(title: tab.title, icon: s.showFavicons ? tab.favicon : nil, selected: tab === activeTab,
                           loaded: tab.isLoaded || tab === activeTab, loading: tab.webView?.isLoading ?? false,
                           audio: tab.isMuted ? .muted : (tab.isPlayingMedia ? .playing : .none), pinned: tab.isPinned,
                           settings: s)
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
        refreshExtensionButtons()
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
        let typed = address.stringValue
        let grew = typed.count > typedText.count && typed.hasPrefix(typedText)
        typedText = typed
        // Inline completion: typing "yo" fills in "youtube.com" with the added part selected.
        if grew, let editor = address.currentEditor() as? NSTextView,
           editor.selectedRange.location == (typed as NSString).length,
           let completion = History.shared.completion(for: typed) {
            let rest = String(completion.dropFirst(typed.count))
            address.stringValue = typed + rest
            editor.selectedRange = NSRange(location: (typed as NSString).length, length: (rest as NSString).length)
            suggestions.update(query: typed + rest)
            return
        }
        suggestions.update(query: typed)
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
            if suggestions.isVisible, let item = suggestions.selected { pick(item, newTab: newTab) }
            else if let url = settings.resolve(address.stringValue) { go(to: url, newTab: newTab) }
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            // With a completion selected, Delete removes just the completion.
            if let editor = textView as NSTextView?, editor.selectedRange.length > 0,
               NSMaxRange(editor.selectedRange) == (address.stringValue as NSString).length,
               editor.selectedRange.location == (typedText as NSString).length {
                address.stringValue = typedText
                suggestions.update(query: typedText)
                return true
            }
            return false
        case #selector(NSResponder.deleteForward(_:)) where NSEvent.modifierFlags.contains(.shift):
            // ⇧⌦ removes a history suggestion, like Chrome.
            guard suggestions.isVisible, let item = suggestions.selected, item.kind == .history else { return false }
            History.shared.delete(item.url.absoluteString)
            suggestions.update(query: typedText)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if suggestions.isVisible { suggestions.hide(); address.stringValue = typedText }
            else if let webView = activeTab?.webView { window?.makeFirstResponder(webView) }
            return true
        default:
            return false
        }
    }

    /// Opens a suggestion. "Switch to tab" suggestions jump to the open tab instead.
    private func pick(_ item: Suggestions.Item, newTab: Bool) {
        if item.kind == .tab, let (browser, tab) = Browser.findTab(url: item.url) {
            suggestions.hide()
            address.stringValue = ""
            addressBar.setFocused(false)
            browser.select(tab)
            browser.window?.makeKeyAndOrderFront(nil)
            return
        }
        go(to: item.url, newTab: newTab)
    }

    static func findTab(url: URL) -> (Browser, Tab)? {
        for browser in all { if let tab = browser.tabs.first(where: { $0.currentURL == url }) { return (browser, tab) } }
        return nil
    }

    func togglePin(_ tab: Tab) {
        guard let old = tabs.firstIndex(of: tab) else { return }
        tabs.remove(at: old)
        tab.isPinned.toggle()
        let pinnedCount = tabs.filter(\.isPinned).count
        tabs.insert(tab, at: pinnedCount)
        rebuildTabStrip()
        scheduleSave()
    }

    private func go(to url: URL, newTab: Bool = false) {
        suggestions.hide()
        guard let tab = newTab ? openTab(url: nil, after: activeTab) : activeTab else { return }
        navigate(tab, to: url)
        if let webView = tab.webView { window?.makeFirstResponder(webView) }
        updateToolbar()
    }

    // MARK: Extensions

    /// Shows pinned extensions in the toolbar. All extensions are in the puzzle-piece menu.
    func setExtensionButtons() {
        let hidden = Set(settings.hiddenExtensions)
        extensionButtons.removeAll()
        var pinned: [NSView] = []
        for context in extensions.contexts where !hidden.contains(context.uniqueIdentifier) {
            let button = ExtensionButton(context: context, target: self, action: #selector(extensionClicked(_:)))
            button.menuProvider = { [weak self] in self?.extensionMenu(for: context) }
            pinned.append(button)
            extensionButtons[context.uniqueIdentifier] = button
        }
        chrome.pinned = pinned
        // The puzzle piece only shows while at least one extension is enabled.
        extensionsButton.isHidden = extensions.contexts.isEmpty
        chrome.needsLayout = true
        refreshExtensionButtons()
    }

    func refreshExtensionButtons() {
        for button in extensionButtons.values { button.refresh(for: activeTab) }
    }

    /// Where an extension's popup opens: its pinned button, or the puzzle piece.
    func button(for context: WKWebExtensionContext) -> NSButton? {
        extensionButtons[context.uniqueIdentifier] ?? extensionsButton
    }

    @objc private func extensionClicked(_ sender: ExtensionButton) {
        sender.context.performAction(for: activeTab)
    }

    @objc private func showExtensionsMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let hidden = Set(settings.hiddenExtensions)
        if extensions.contexts.isEmpty {
            let none = NSMenuItem(title: "No extensions installed", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for context in extensions.contexts {
            let name = context.webExtension.displayName ?? context.uniqueIdentifier
            let item = ClosureMenuItem(title: name, image: ExtensionButton.icon(for: context, tab: activeTab)) { [weak self] in
                context.performAction(for: self?.activeTab)
            }
            item.submenu = extensionMenu(for: context)
            item.state = hidden.contains(context.uniqueIdentifier) ? .off : .on
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Manage Extensions…", image: Icons.symbol("gearshape")) {
            SettingsWindow.show(.extensions)
        })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func extensionMenu(for context: WKWebExtensionContext) -> NSMenu {
        let menu = NSMenu()
        let id = context.uniqueIdentifier
        let pinned = !settings.hiddenExtensions.contains(id)
        menu.addItem(ClosureMenuItem(title: "Open") { [weak self] in context.performAction(for: self?.activeTab) })
        menu.addItem(ClosureMenuItem(title: pinned ? "Unpin from Toolbar" : "Pin to Toolbar",
                                     image: Icons.symbol(pinned ? "pin.slash" : "pin")) {
            if pinned { SettingsStore.shared.settings.hiddenExtensions.append(id) }
            else { SettingsStore.shared.settings.hiddenExtensions.removeAll { $0 == id } }
        })
        if let options = context.optionsPageURL {
            menu.addItem(ClosureMenuItem(title: "Options") { [weak self] in self?.openTab(url: options) })
        }
        if let action = context.action(for: activeTab), !action.menuItems.isEmpty {
            menu.addItem(.separator())
            action.menuItems.forEach { menu.addItem($0) }
        }
        return menu
    }

    // MARK: Actions (also reached from the menu bar through the responder chain)

    @objc func newTab(_ sender: Any?) { openTab(url: nil, after: activeTab) }
    @objc func closeTab(_ sender: Any?) { if let activeTab { close(activeTab) } }
    @objc func focusAddress(_ sender: Any?) { window?.makeFirstResponder(address) }
    @objc func goBack(_ sender: Any?) { activeTab?.webView?.goBack() }
    @objc func goForward(_ sender: Any?) { activeTab?.webView?.goForward() }
    @objc func goHome(_ sender: Any?) {
        guard let tab = activeTab else { return }
        if let url = settings.resolve(settings.homePage) { navigate(tab, to: url) }
        else if !tab.isBlank { openTab(url: nil, after: tab) }   // No home page set: the New Tab page is home.
    }
    @objc func reloadPage(_ sender: Any?) {
        guard let webView = activeTab?.webView else { return }
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }
    @objc func zoomIn(_ sender: Any?) { setZoom { min($0 + 0.1, 3) } }
    @objc func zoomOut(_ sender: Any?) { setZoom { max($0 - 0.1, 0.3) } }
    @objc func zoomReset(_ sender: Any?) { setZoom { _ in self.settings.defaultZoom } }

    /// Changes the zoom and remembers it for this site.
    private func setZoom(_ change: (Double) -> Double) {
        guard let webView = activeTab?.webView else { return }
        let level = (change(Double(webView.pageZoom)) * 100).rounded() / 100
        webView.pageZoom = level
        SiteZoom.set(level, for: webView.url)
    }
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
    /// Bookmarks the page if needed, then shows the star popover to rename or remove it.
    @objc func bookmarkPage(_ sender: Any?) {
        guard let tab = activeTab, let url = tab.currentURL else { return }
        let isNew = !Bookmarks.shared.contains(url)
        if isNew { Bookmarks.shared.toggle(url: url, title: tab.title) }
        let star = addressBar.star
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: BookmarkPopover(url: url, isNew: isNew) {
            popover.performClose(nil)
        })
        popover.show(relativeTo: star.bounds, of: star, preferredEdge: .minY)
    }

    @objc func newWindow(_ sender: Any?) { Browser.openWindow(url: nil) }
    @objc func newPrivateWindow(_ sender: Any?) { Browser.openWindow(url: nil, private: true) }

    /// Opens the windows saved last time, or one new window if there are none.
    static func openSavedWindows() {
        let sessions = SettingsStore.shared.settings.restoreSession ? savedSessions() : []
        for session in sessions.isEmpty ? [nil] : sessions.map(Optional.some) {
            let browser = Browser()
            browser.showWindow(nil)
            browser.restore(session)
        }
    }

    /// Opens a new browser window with one tab.
    @discardableResult
    static func openWindow(url: URL?, private isPrivate: Bool = false) -> Browser {
        let browser = Browser(private: isPrivate)
        browser.showWindow(nil)
        browser.openTab(url: url)
        browser.setExtensionButtons()
        return browser
    }

    /// ⇧⌘A: search the open tabs in every window.
    @objc func searchTabs(_ sender: Any?) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: TabSearchView { browser, tab in
            popover.performClose(nil)
            browser.select(tab)
            browser.window?.makeKeyAndOrderFront(nil)
        })
        let anchor = chrome.tabStrip.newTabButton
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    @objc func copyCleanLink(_ sender: Any?) {
        guard let url = activeTab?.currentURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(CleanLink.clean(url).absoluteString, forType: .string)
    }

    @objc func printPage(_ sender: Any?) {
        guard let webView = activeTab?.webView, let window else { return }
        let op = webView.printOperation(with: .shared)
        op.view?.frame = webView.bounds
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// ⌘S: saves the page as a Web Archive (opens in Safari or Pebble with everything included).
    @objc func savePage(_ sender: Any?) {
        guard let tab = activeTab, let webView = tab.webView, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.webArchive]
        panel.nameFieldStringValue = tab.title.replacingOccurrences(of: "/", with: "-") + ".webarchive"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            webView.createWebArchiveData { result in
                if case .success(let data) = result { try? data.write(to: url) }
            }
        }
    }

    @objc func reloadIgnoringCache(_ sender: Any?) { activeTab?.webView?.reloadFromOrigin() }

    /// Esc while a page is loading stops it.
    override func cancelOperation(_ sender: Any?) {
        if let webView = activeTab?.webView, webView.isLoading { webView.stopLoading() }
    }

    @objc private func showDownloads(_ sender: Any?) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: DownloadsPanel())
        popover.show(relativeTo: downloadsButton.bounds, of: downloadsButton, preferredEdge: .minY)
    }

    private func downloadsChanged() {
        let downloads = Downloads.shared
        let wasHidden = downloadsButton.isHidden
        downloadsButton.isHidden = downloads.items.isEmpty
        downloadsButton.setSymbol(downloads.activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle",
                                  tint: downloads.activeCount > 0 ? Look.accent : nil)
        if wasHidden != downloadsButton.isHidden { chrome.needsLayout = true }
        // A new download: open the panel in the window you're using, like Chrome's download bubble.
        let started = downloads.items.count > downloadCount
        downloadCount = downloads.items.count
        if started, Browser.focused === self, window?.isKeyWindow == true {
            chrome.layoutSubtreeIfNeeded()
            showDownloads(nil)
        }
    }

    // MARK: Page messages

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["t"] as? String,
              let tab = tabs.first(where: { $0.webView === message.webView }) else { return }
        switch kind {
        case "link":
            if tab === activeTab { card.showLink(body["u"] as? String ?? "") }
        case "allowhttp":
            // Only from Pebble's own "doesn't support a secure connection" page.
            guard message.frameInfo.isMainFrame, tab.isShowingErrorPage,
                  let u = (body["u"] as? String).flatMap(URL.init(string:)), let host = u.host() else { return }
            Tab.allowedHTTP.insert(host)
            navigate(tab, to: u)
        case "media":
            tab.mediaChanged(frame: body["f"] as? String ?? "", playing: body["p"] as? Bool ?? false, info: message.frameInfo)
        default: break
        }
    }
    @objc func toggleBookmarksBar(_ sender: Any?) { SettingsStore.shared.settings.showBookmarksBar.toggle() }
    @objc func toggleVerticalTabs(_ sender: Any?) { SettingsStore.shared.settings.verticalTabs.toggle() }
    @objc func checkForUpdates(_ sender: Any?) { Updater.shared.check(userInitiated: true) }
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

    /// The ☰ panel: a themed popover in place of a system menu.
    @objc private func showMenu(_ sender: NSButton) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuPanel(browser: self) { popover.performClose(nil) })
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    var zoomPercent: Int { Int(((activeTab?.webView.map { Double($0.pageZoom) } ?? settings.defaultZoom) * 100).rounded()) }

    /// Recently closed tabs, newest first. `index` is the position in the closed list for `reopenClosed(at:)`.
    var recentlyClosed: [(index: Int, title: String, url: URL?)] {
        closedTabs.enumerated().reversed().map { ($0.offset, $0.element.title, $0.element.url) }
    }

    func reopenClosed(at index: Int) {
        guard closedTabs.indices.contains(index) else { return }
        let closed = closedTabs.remove(at: index)
        let tab = Tab(browser: self, url: closed.url, title: closed.title, state: closed.state)
        insert(tab, after: nil, select: true, at: closed.index)
    }

    @objc func showHistory(_ sender: Any?) { HistoryWindow.show() }

    private func cycleTab(_ step: Int) {
        guard let tab = activeTab, let i = tabs.firstIndex(of: tab), tabs.count > 1 else { return }
        select(tabs[(i + step + tabs.count) % tabs.count])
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

/// Forwards page messages without the content controller keeping the window alive.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
