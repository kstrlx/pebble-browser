import AppKit
import WebKit

/// Loads web extensions from ~/Library/Application Support/PebbleBrowser/Extensions/<name>/
/// (each folder holds an unpacked extension with a manifest.json) and connects them to the browser.
@MainActor
final class ExtensionHost: NSObject, WKWebExtensionControllerDelegate {
    let controller = WKWebExtensionController(configuration: .default())
    weak var browser: Browser?
    private(set) var contexts: [WKWebExtensionContext] = []

    override init() {
        super.init()
        controller.delegate = self
    }

    func loadAll() async {
        let folder = Settings.dir.appendingPathComponent("Extensions")
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for dir in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path) {
            do {
                let ext = try await WKWebExtension(resourceBaseURL: dir)
                let context = WKWebExtensionContext(for: ext)
                // A stable id keeps the extension's saved settings across launches.
                context.uniqueIdentifier = dir.lastPathComponent
                context.isInspectable = true
                // You installed it by putting it in the folder, so grant what it asks for.
                for permission in ext.requestedPermissions {
                    context.setPermissionStatus(.grantedExplicitly, for: permission)
                }
                for pattern in ext.allRequestedMatchPatterns {
                    context.setPermissionStatus(.grantedExplicitly, for: pattern)
                }
                try controller.load(context)
                contexts.append(context)
                ext.errors.forEach { NSLog("PebbleBrowser: \(dir.lastPathComponent): \($0.localizedDescription)") }
            } catch {
                NSLog("PebbleBrowser: could not load extension \(dir.lastPathComponent): \(error.localizedDescription)")
            }
        }
        browser?.setExtensionButtons(contexts)
    }

    // MARK: Delegate

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        browser.map { [$0] } ?? []
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        browser
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let tab = browser?.openTab(url: configuration.url, select: configuration.shouldBeActive)
        completionHandler(tab, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        // One window only: new-window requests open as tabs.
        for url in configuration.tabURLs { browser?.openTab(url: url) }
        completionHandler(browser, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let url = extensionContext.optionsPageURL { browser?.openTab(url: url) }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        completionHandler(permissions, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        completionHandler(urls, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        completionHandler(matchPatterns, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        guard let popover = action.popupPopover, let button = browser?.button(for: context) else {
            completionHandler(nil)
            return
        }
        popover.behavior = .transient
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Some popups report a huge content size; keep them menu-sized.
        let size = popover.contentSize
        popover.contentSize = NSSize(width: min(max(size.width, 280), 400), height: min(max(size.height, 200), 600))
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        browser?.refreshExtensionButtons()
    }
}
