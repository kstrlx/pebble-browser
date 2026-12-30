import AppKit
import WebKit

/// One tab. The WKWebView (and its page process) exists only while the tab is loaded;
/// an unloaded tab keeps just its URL, title and back/forward state.
@MainActor
final class Tab: NSObject {
    weak var browser: Browser?
    private(set) var webView: WKWebView?
    private(set) var url: URL?
    private(set) var title: String
    private var savedState: Any?
    var lastActive = Date()
    private var lastCrash: Date?
    /// The page in the web view is one of Pebble's error pages (kept out of history).
    private var showingErrorPage = false
    var favicon: NSImage?
    /// Pinned tabs sit at the start of the tab bar as icons.
    var isPinned = false
    /// The http:// address of a page Pebble upgraded to https:// (HTTPS-only mode).
    private var upgradedFrom: URL?
    /// Hosts you chose to open over plain http this session.
    static var allowedHTTP: Set<String> = []
    private var isPrivate: Bool { browser?.isPrivate ?? false }
    private var observers: [NSKeyValueObservation] = []
    /// Media is playing in some frame (from the page helper script).
    private(set) var isPlayingMedia = false
    /// Muted from the tab's speaker button. Stays muted across page loads.
    private(set) var isMuted = false
    private var mediaFrames: [String: WKFrameInfo] = [:]

    init(browser: Browser, url: URL?, title: String? = nil, state: Any? = nil) {
        self.browser = browser
        self.url = url
        self.title = title ?? url?.host() ?? "New Tab"
        self.savedState = state
        self.favicon = Favicons.cached(for: url)
        super.init()
    }

    /// Wraps a web view WebKit made for a page-opened window (window.open, target=_blank),
    /// so the opener link keeps working (sign-in popups need it).
    init(browser: Browser, adopting webView: WKWebView) {
        self.browser = browser
        self.title = "New Tab"
        super.init()
        attach(webView)
    }

    func setTitleForTesting(_ title: String) { self.title = title }
    var isLoaded: Bool { webView != nil }
    var isShowingErrorPage: Bool { showingErrorPage }

    static func isLocal(_ host: String) -> Bool {
        host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost")
            || host.allSatisfy { $0.isNumber || $0 == "." } || host.contains(":")
    }
    var isBlank: Bool { url == nil && webView == nil }
    var currentURL: URL? { webView?.url ?? url }

    /// Creates the web view if needed and starts loading.
    @discardableResult
    func load() -> WKWebView {
        if let webView { return webView }
        let webView = WKWebView(frame: .zero, configuration: browser!.webViewConfiguration())
        webView.customUserAgent = Browser.userAgent
        attach(webView)
        webView.pageZoom = SiteZoom.level(for: url)
        if let state = savedState {
            webView.interactionState = state
            savedState = nil
        } else if let url {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func navigate(to url: URL) {
        self.url = url
        if let webView { webView.load(URLRequest(url: url)) }
    }

    /// Destroys the web view; its page process exits. Back/forward and scroll are kept.
    func unload() {
        guard let webView else { return }
        savedState = webView.interactionState
        url = webView.url ?? url
        observers.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        self.webView = nil
        mediaFrames.removeAll()
        isPlayingMedia = false
    }

    // MARK: Media

    func mediaChanged(frame: String, playing: Bool, info: WKFrameInfo) {
        mediaFrames[frame] = playing ? info : nil
        let now = !mediaFrames.isEmpty
        guard now != isPlayingMedia else { return }
        isPlayingMedia = now
        browser?.tabDidChange(self, .playingAudio)
    }

    func toggleMute() {
        isMuted.toggle()
        applyMute()
        browser?.tabDidChange(self, .muted)
    }

    private func applyMute() {
        guard let webView else { return }
        let js = "window.__pebbleMute&&window.__pebbleMute(\(isMuted))"
        webView.evaluateJavaScript(js)
        for info in mediaFrames.values where !info.isMainFrame {
            webView.evaluateJavaScript(js, in: info, in: .page) { _ in }
        }
    }

    /// Back/forward state as Data, for saving the session.
    var stateData: Data? { (webView?.interactionState ?? savedState) as? Data }

    private func attach(_ webView: WKWebView) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        self.webView = webView
        observers = [
            webView.observe(\.title) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self, let t = wv.title, !t.isEmpty else { return }
                    self.title = t
                    if let u = wv.url, !self.isPrivate { History.shared.updateTitle(u, title: t) }
                    self.browser?.tabDidChange(self, .title)
                }
            },
            webView.observe(\.url) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self, let u = wv.url else { return }
                    self.url = u
                    self.browser?.tabDidChange(self, .URL)
                }
            },
            webView.observe(\.isLoading) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.browser?.tabDidChange(self, .loading)
                }
            },
            webView.observe(\.estimatedProgress) { [weak self] _, _ in
                MainActor.assumeIsolated { if let self { self.browser?.tabProgressChanged(self) } }
            },
            webView.observe(\.canGoBack) { [weak self] _, _ in
                MainActor.assumeIsolated { if let self { self.browser?.tabDidChange(self, []) } }
            },
        ]
    }
}

// MARK: - Navigation

extension Tab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload { decisionHandler(.download); return }
        // HTTPS-only: try the secure version of plain-http pages first.
        if SettingsStore.shared.settings.httpsOnly, action.targetFrame?.isMainFrame ?? true,
           let url = action.request.url, url.scheme == "http", let host = url.host(),
           !Tab.allowedHTTP.contains(host), !Tab.isLocal(host),
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
            if let secure = parts.url {
                decisionHandler(.cancel)
                upgradedFrom = url
                webView.load(URLRequest(url: secure))
                return
            }
        }
        // Cmd-click a link: open it in a background tab.
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command),
           let url = action.request.url {
            browser?.openTab(url: url, select: action.modifierFlags.contains(.shift), after: self)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        Downloads.shared.track(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        Downloads.shared.track(download)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url else { return }
        if isMuted { applyMute() }
        if showingErrorPage { showingErrorPage = false; return }
        upgradedFrom = nil
        guard !isPrivate else { return }
        History.shared.record(url, title: webView.title)
        guard SettingsStore.shared.settings.showFavicons else { return }
        Favicons.fetch(from: webView) { [weak self] image in
            guard let self, self.webView?.url?.host() == url.host() else { return }
            self.favicon = image
            self.browser?.tabDidChange(self, [])
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        mediaFrames.removeAll()
        if isPlayingMedia { isPlayingMedia = false }
        if !showingErrorPage { webView.pageZoom = SiteZoom.level(for: webView.url) }
        favicon = Favicons.cached(for: webView.url)
        browser?.tabDidChange(self, [])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Reload once; if the page crashes again within a minute, show the crash page instead.
        if let last = lastCrash, Date().timeIntervalSince(last) < 60, let url = webView.url ?? url {
            showingErrorPage = true
            ErrorPage.show(in: webView, url: url, kind: .crashed)
        } else {
            webView.reload()
        }
        lastCrash = Date()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showError(error, in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showError(error, in: webView)
    }

    private func showError(_ error: Error, in webView: WKWebView) {
        let e = error as NSError
        // Not failures: a navigation replaced by another, or turned into a download.
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && (e.code == 102 || e.code == 204) { return }
        let failed = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url ?? url
        guard let failed else { return }
        if let original = upgradedFrom, original.host() == failed.host() {
            // The secure version didn't load: ask before using plain http.
            upgradedFrom = nil
            showingErrorPage = true
            ErrorPage.show(in: webView, url: original, kind: .noHTTPS)
            return
        }
        showingErrorPage = true
        ErrorPage.show(in: webView, url: failed, kind: ErrorPage.Kind(e))
    }
}

// MARK: - Page UI (popups, alerts, file pickers)

extension Tab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser else { return nil }
        let newView = WKWebView(frame: .zero, configuration: configuration)
        newView.customUserAgent = Browser.userAgent
        browser.adoptTab(Tab(browser: browser, adopting: newView), after: self)
        return newView
    }

    func webViewDidClose(_ webView: WKWebView) {
        browser?.close(self)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        present(alert) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host() ?? "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        present(alert) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        present(alert) { completionHandler($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        guard let window = browser?.window else { completionHandler(nil); return }
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }

    private func present(_ alert: NSAlert, _ done: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = browser?.window { alert.beginSheetModal(for: window, completionHandler: done) }
        else { done(alert.runModal()) }
    }
}

// MARK: - Web extension tab

extension Tab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { browser }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { browser?.tabs.firstIndex(of: self) ?? 0 }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func url(for context: WKWebExtensionContext) -> URL? { currentURL }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(webView?.isLoading ?? false) }
    func isSelected(for context: WKWebExtensionContext) -> Bool { browser?.activeTab === self }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        browser?.navigate(self, to: url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if fromOrigin { webView?.reloadFromOrigin() } else { webView?.reload() }
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        webView?.goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        webView?.goForward()
        completionHandler(nil)
    }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        browser?.select(self)
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        browser?.close(self)
        completionHandler(nil)
    }
}
