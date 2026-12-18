import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var browser: Browser?
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build()
        let browser = Browser()
        self.browser = browser
        browser.showWindow(nil)
        browser.restoreSession()
        pendingURLs.forEach { browser.openTab(url: $0) }
        pendingURLs.removeAll()
        Task { await browser.extensions.loadAll() }
        Updater.shared.start()
        NSApp.activate()
    }

    // Lets Pebble Browser be picked as the default browser.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let browser else { pendingURLs += urls; return }
        urls.forEach { browser.openTab(url: $0) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        browser?.saveSession()
    }
}
