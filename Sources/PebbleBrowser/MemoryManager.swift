import Foundation
import WebKit

/// Keeps memory low by unloading background tabs, counted across every window:
/// - tabs left alone longer than `unloadAfterMinutes`
/// - the least recently used tabs once more than `maxLiveTabs` are loaded
/// - every background tab when macOS reports memory pressure
/// A tab playing audio or video is never unloaded, and neither is the tab showing in a window.
@MainActor
final class MemoryManager {
    static let shared = MemoryManager()
    private var settings: Settings { SettingsStore.shared.settings }
    private var timer: Timer?
    private var pressure: DispatchSourceMemoryPressure?

    private init() {}

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enforceCap() }
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.sleepBackgroundTabs()
                // Cached icons and responses reload from disk or the network when needed.
                Favicons.trim()
                URLCache.shared.removeAllCachedResponses()
            }
        }
        source.resume()
        pressure = source
    }

    private var allTabs: [Tab] { Browser.all.flatMap(\.tabs) }
    var tabCount: Int { allTabs.count }
    var loadedCount: Int { allTabs.filter(\.isLoaded).count }

    func enforceCap() {
        let background = backgroundTabs().sorted { $0.lastActive < $1.lastActive }
        let excess = loadedCount - max(settings.maxLiveTabs, 1)
        if excess > 0 { background.prefix(excess).forEach(unloadIfQuiet) }
    }

    func sleepBackgroundTabs() { backgroundTabs().forEach(unloadIfQuiet) }

    private func sweep() {
        let cutoff = Date().addingTimeInterval(-settings.unloadAfterMinutes * 60)
        backgroundTabs().filter { $0.lastActive < cutoff }.forEach(unloadIfQuiet)
        enforceCap()
    }

    private func backgroundTabs() -> [Tab] {
        allTabs.filter { $0.isLoaded && $0.browser?.activeTab !== $0 }
    }

    private func unloadIfQuiet(_ tab: Tab) {
        guard let webView = tab.webView else { return }
        webView.requestMediaPlaybackState { [weak tab] state in
            MainActor.assumeIsolated {
                guard let tab, let browser = tab.browser, state != .playing, tab !== browser.activeTab, tab.isLoaded else { return }
                tab.unload()
                browser.tabDidChange(tab, [])
            }
        }
    }
}
