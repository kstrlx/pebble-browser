import AppKit
import SwiftUI
import WebKit

/// The browser window: chrome (tabs, toolbar, bookmarks, find) above a page card.
@MainActor
final class Browser: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, WKScriptMessageHandler {
    /// Every open browser window, oldest first.
    private(set) static var all: [Browser] = []
    /// The browser window used last (for menu commands, links from other apps and extensions).
    static var focused: Browser? { lastFocused ?? all.last }
    private static weak var lastFocused: Browser?

    var settings: Settings { SettingsStore.shared.settings }
    private(set) var tabs: [Tab] = []
    private(set) weak var activeTab: Tab?
    private let userContent = WKUserContentController()
    private var memory: MemoryManager!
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
    private let lookButton = ToolbarButton(symbol: "paintpalette", label: "Pebble Look")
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
        memory = MemoryManager(browser: self)
        extensions.controller.didOpenWindow(self)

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
        config.websiteDataStore = .default()
        config.userContentController = userContent
        config.webExtensionController = extensions.controller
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
        if tab === activeTab, card.page != nil { return }
        let previous = activeTab
        previous?.lastActive = Date()
        activeTab = tab
        tab.lastActive = Date()
        showActiveTab()
        extensions.controller.didActivateTab(tab, previousActiveTab: previous)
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

    struct SavedTab: Codable { var url: String?; var title: String; var state: Data? }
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
            tabs.append(tab)
            extensions.controller.didOpenTab(tab)
        }
        // Only the active tab loads now; the rest load when clicked.
        select(tabs[min(max(session.active, 0), tabs.count - 1)])
    }

    private var snapshot: Session {
        Session(tabs: tabs.map { SavedTab(url: $0.currentURL?.absoluteString, title: $0.title, state: $0.stateData) },
                active: activeTab.flatMap { tabs.firstIndex(of: $0) } ?? 0)
    }

    /// Saves every open window's tabs.
    static func saveAll() {
        saveWork?.cancel()
        let file = SessionFile(windows: all.map(\.snapshot).filter { !$0.tabs.isEmpty })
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
        if Browser.all.count > 1 {
            Browser.all.removeAll { $0 === self }
            Browser.saveAll()
        } else {
            Browser.saveAll()
            Browser.all.removeAll { $0 === self }
        }
        tabs.forEach { $0.unload() }
        userContent.removeScriptMessageHandler(forName: "pebble")
        suggestions.hide()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        extensions.controller.didCloseWindow(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Browser.lastFocused = self
        extensions.controller.didFocusWindow(self)
    }
    func windowDidEnterFullScreen(_ notification: Notification) { chrome.fullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) { chrome.fullScreen = false }
    func windowDidResize(_ notification: Notification) { suggestions.hide() }

    // MARK: Layout

    private func wireUp() {
        chrome.navButtons = [backButton, forwardButton, reloadButton, homeButton]
        for (button, action) in [(backButton, #selector(goBack(_:))), (forwardButton, #selector(goForward(_:))),
                                 (reloadButton, #selector(reloadPage(_:))), (homeButton, #selector(goHome(_:))),
                                 (menuButton, #selector(showMenu(_:))), (lookButton, #selector(showLook(_:))),
                                 (extensionsButton, #selector(showExtensionsMenu(_:))),
                                 (downloadsButton, #selector(showDownloads(_:)))] {
            button.target = self
            button.action = action
        }
        downloadsButton.isHidden = Downloads.shared.items.isEmpty
        chrome.endButtons = [downloadsButton, extensionsButton, lookButton, menuButton]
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
                           loaded: tab.isLoaded || tab === activeTab, loading: tab.webView?.isLoading ?? false,
                           audio: tab.isMuted ? .muted : (tab.isPlayingMedia ? .playing : .none), settings: s)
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
            if suggestions.isVisible, let item = suggestions.selected { go(to: item.url, newTab: newTab) }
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

    /// Opens a new browser window with one tab.
    @discardableResult
    static func openWindow(url: URL?) -> Browser {
        let browser = Browser()
        browser.showWindow(nil)
        browser.openTab(url: url)
        browser.setExtensionButtons()
        return browser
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
        case "media":
            tab.mediaChanged(frame: body["f"] as? String ?? "", playing: body["p"] as? Bool ?? false, info: message.frameInfo)
        default: break
        }
    }
    @objc func toggleBookmarksBar(_ sender: Any?) { SettingsStore.shared.settings.showBookmarksBar.toggle() }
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
