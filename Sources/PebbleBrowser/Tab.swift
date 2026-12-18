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
    var favicon: NSImage?
    private var observers: [NSKeyValueObservation] = []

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

    var isLoaded: Bool { webView != nil }
    var isBlank: Bool { url == nil && webView == nil }
    var currentURL: URL? { webView?.url ?? url }

    /// Creates the web view if needed and starts loading.
    @discardableResult
    func load() -> WKWebView {
        if let webView { return webView }
        let webView = WKWebView(frame: .zero, configuration: browser!.webViewConfiguration())
        attach(webView)
        webView.pageZoom = SettingsStore.shared.settings.defaultZoom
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
                    if let u = wv.url { History.shared.updateTitle(u, title: t) }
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
        History.shared.record(url, title: webView.title)
        guard SettingsStore.shared.settings.showFavicons else { return }
        Favicons.fetch(from: webView) { [weak self] image in
            guard let self, self.webView?.url?.host() == url.host() else { return }
            self.favicon = image
            self.browser?.tabDidChange(self, [])
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        favicon = Favicons.cached(for: webView.url)
        browser?.tabDidChange(self, [])
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }
}

// MARK: - Page UI (popups, alerts, file pickers)

extension Tab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser else { return nil }
        let newView = WKWebView(frame: .zero, configuration: configuration)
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
