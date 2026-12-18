import Foundation
import WebKit

/// Keeps memory low by unloading background tabs:
/// - tabs left alone longer than `unloadAfterMinutes`
/// - the least recently used tabs once more than `maxLiveTabs` are loaded
/// - every background tab when macOS reports memory pressure
/// A tab playing audio or video is never unloaded.
@MainActor
final class MemoryManager {
    private unowned let browser: Browser
    private var settings: Settings { SettingsStore.shared.settings }
    private var timer: Timer?
    private var pressure: DispatchSourceMemoryPressure?

    init(browser: Browser) {
        self.browser = browser
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.backgroundTabs().forEach { self?.unloadIfQuiet($0) }
                // Cached icons and responses reload from disk or the network when needed.
                Favicons.trim()
                URLCache.shared.removeAllCachedResponses()
            }
        }
        source.resume()
        pressure = source
    }

    func enforceCap() {
        let loaded = backgroundTabs().sorted { $0.lastActive < $1.lastActive }
        let excess = loaded.count + 1 - max(settings.maxLiveTabs, 1)
        if excess > 0 { loaded.prefix(excess).forEach(unloadIfQuiet) }
    }

    private func sweep() {
        let cutoff = Date().addingTimeInterval(-settings.unloadAfterMinutes * 60)
        backgroundTabs().filter { $0.lastActive < cutoff }.forEach(unloadIfQuiet)
        enforceCap()
    }

    private func backgroundTabs() -> [Tab] {
        browser.tabs.filter { $0.isLoaded && $0 !== browser.activeTab }
    }

    private func unloadIfQuiet(_ tab: Tab) {
        guard let webView = tab.webView else { return }
        webView.requestMediaPlaybackState { [weak self, weak tab] state in
            MainActor.assumeIsolated {
                guard let self, let tab, state != .playing, tab !== self.browser.activeTab, tab.isLoaded else { return }
                tab.unload()
                self.browser.tabDidChange(tab, [])
            }
        }
    }
}
