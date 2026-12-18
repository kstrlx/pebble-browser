import AppKit
import WebKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launched = false
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        AppIcon.applyToDock()
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppIcon.applyToDock() }
        }
        // Reopen every window from last time, each with its tabs.
        let sessions = SettingsStore.shared.settings.restoreSession ? Browser.savedSessions() : []
        for session in sessions.isEmpty ? [nil] : sessions.map(Optional.some) {
            let browser = Browser()
            browser.showWindow(nil)
            browser.restore(session)
        }
        pendingURLs.forEach { Browser.focused?.openTab(url: $0) }
        pendingURLs.removeAll()
        launched = true
        Task { await ExtensionHost.shared.loadAll() }
        Updater.shared.start()
        NSApp.activate()
    }

    // Lets Pebble Browser be picked as the default browser.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else { pendingURLs += urls; return }
        let browser = Browser.focused ?? Browser.openWindow(url: nil)
        urls.forEach { browser.openTab(url: $0) }
        browser.window?.makeKeyAndOrderFront(nil)
    }

    @objc func newWindow(_ sender: Any?) { Browser.openWindow(url: nil) }
    @objc func showShortcuts(_ sender: Any?) { ShortcutsSheet.show() }

    /// With "Clear browsing data when Pebble quits" on, wipes history and site data before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Browser.saveAll()
        guard SettingsStore.shared.settings.clearOnQuit else { return .terminateNow }
        History.shared.clear()
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        Browser.saveAll()
    }
}
