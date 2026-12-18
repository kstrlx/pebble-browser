import AppKit
import WebKit

/// Web extensions. Each lives in ~/Library/Application Support/PebbleBrowser/Extensions/<id>/
/// as an unpacked extension with a manifest.json. Only enabled ones are loaded, so a browser
/// with none enabled runs no extension code at all.
@MainActor
final class ExtensionHost: NSObject, ObservableObject, WKWebExtensionControllerDelegate {
    static let shared = ExtensionHost()

    /// One installed extension, enabled or not.
    struct Installed: Identifiable, Equatable {
        let id: String
        let name: String
        let version: String
        var enabled: Bool
    }

    /// Extensions Pebble can download and install for you (Safari builds only).
    struct CatalogItem: Identifiable {
        let id: String
        let name: String
        let summary: String
        /// GitHub repository whose latest release has a "*.safari.zip" asset.
        let repo: String
    }

    static let catalog: [CatalogItem] = [
        CatalogItem(id: "ublock-origin-lite", name: "uBlock Origin Lite",
                    summary: "Blocks ads and trackers with almost no memory use.",
                    repo: "uBlockOrigin/uBOL-home"),
    ]

    let controller = WKWebExtensionController(configuration: .default())
    /// The window extension actions and popups use.
    var browser: Browser? { Browser.focused.flatMap { $0.isPrivate ? nil : $0 } ?? Browser.all.last { !$0.isPrivate } }
    /// Loaded (enabled) extensions.
    private(set) var contexts: [WKWebExtensionContext] = []
    @Published private(set) var installed: [Installed] = []
    @Published private(set) var busy: Set<String> = []
    @Published var message = ""

    static var folder: URL {
        let dir = Settings.dir.appendingPathComponent("Extensions")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    override init() {
        super.init()
        controller.delegate = self
    }

    /// Finds installed extensions and loads the enabled ones.
    func loadAll() async {
        scan()
        for item in installed where item.enabled { await load(item.id) }
        Browser.all.forEach { $0.setExtensionButtons() }
    }

    private func scan() {
        let disabled = Set(SettingsStore.shared.settings.disabledExtensions)
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        installed = dirs.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { dir in
            let manifest = dir.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifest),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            var name = json["name"] as? String ?? dir.lastPathComponent
            if name.hasPrefix("__MSG_") { name = Self.catalog.first { $0.id == dir.lastPathComponent }?.name ?? dir.lastPathComponent }
            return Installed(id: dir.lastPathComponent, name: name, version: json["version"] as? String ?? "",
                             enabled: !disabled.contains(dir.lastPathComponent))
        }
    }

    private func load(_ id: String) async {
        guard !contexts.contains(where: { $0.uniqueIdentifier == id }) else { return }
        let dir = Self.folder.appendingPathComponent(id)
        do {
            let ext = try await WKWebExtension(resourceBaseURL: dir)
            let context = WKWebExtensionContext(for: ext)
            // A stable id keeps the extension's saved settings across launches.
            context.uniqueIdentifier = id
            context.isInspectable = true
            // You chose to install it, so grant what it asks for.
            for permission in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
            for pattern in ext.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
            try controller.load(context)
            contexts.append(context)
            ext.errors.forEach { NSLog("PebbleBrowser: \(id): \($0.localizedDescription)") }
        } catch {
            NSLog("PebbleBrowser: could not load extension \(id): \(error.localizedDescription)")
            message = "Couldn't load \(id): \(error.localizedDescription)"
        }
    }

    private func unload(_ id: String) {
        guard let context = contexts.first(where: { $0.uniqueIdentifier == id }) else { return }
        try? controller.unload(context)
        contexts.removeAll { $0 === context }
    }

    func setEnabled(_ id: String, _ on: Bool) {
        var disabled = SettingsStore.shared.settings.disabledExtensions.filter { $0 != id }
        if !on { disabled.append(id) }
        SettingsStore.shared.settings.disabledExtensions = disabled
        if let i = installed.firstIndex(where: { $0.id == id }) { installed[i].enabled = on }
        Task {
            if on { await load(id) } else { unload(id) }
            Browser.all.forEach { $0.setExtensionButtons() }
        }
    }

    /// Moves an extension's folder to the Trash.
    func remove(_ id: String) {
        unload(id)
        try? FileManager.default.trashItem(at: Self.folder.appendingPathComponent(id), resultingItemURL: nil)
        SettingsStore.shared.settings.disabledExtensions.removeAll { $0 == id }
        scan()
        Browser.all.forEach { $0.setExtensionButtons() }
    }

    /// Downloads the latest Safari build from the item's GitHub releases and installs it (or updates it).
    func install(_ item: CatalogItem) {
        busy.insert(item.id)
        message = ""
        Task {
            defer { busy.remove(item.id) }
            do {
                let api = URL(string: "https://api.github.com/repos/\(item.repo)/releases/latest")!
                let (data, _) = try await URLSession.shared.data(from: api)
                let release = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let assets = release?["assets"] as? [[String: Any]] ?? []
                guard let link = assets.compactMap({ $0["browser_download_url"] as? String }).first(where: { $0.hasSuffix(".safari.zip") }),
                      let zipURL = URL(string: link) else { throw InstallError("No Safari build in the latest release.") }
                let (zip, _) = try await URLSession.shared.download(from: zipURL)
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: tmp) }
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                let unzip = Process()
                unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                unzip.arguments = ["-x", "-k", zip.path, tmp.path]
                try unzip.run()
                unzip.waitUntilExit()
                guard let root = Self.manifestFolder(in: tmp) else { throw InstallError("The download has no manifest.json.") }
                try put(root, as: item.id)
                message = "Installed \(item.name)."
            } catch {
                message = "Couldn't install \(item.name): \(error.localizedDescription)"
            }
        }
    }

    /// Installs an unpacked extension folder you pick (it must contain manifest.json).
    func installFolder(_ url: URL) {
        guard let root = Self.manifestFolder(in: url) else { message = "That folder has no manifest.json."; return }
        do {
            try put(root, as: url.lastPathComponent.lowercased().replacingOccurrences(of: " ", with: "-"), copy: true)
            message = "Installed \(url.lastPathComponent)."
        } catch { message = "Couldn't install: \(error.localizedDescription)" }
    }

    private func put(_ source: URL, as id: String, copy: Bool = false) throws {
        unload(id)
        let dest = Self.folder.appendingPathComponent(id)
        try? FileManager.default.removeItem(at: dest)
        if copy { try FileManager.default.copyItem(at: source, to: dest) } else { try FileManager.default.moveItem(at: source, to: dest) }
        SettingsStore.shared.settings.disabledExtensions.removeAll { $0 == id }
        scan()
        Task { await load(id); Browser.all.forEach { $0.setExtensionButtons() } }
    }

    private static func manifestFolder(in dir: URL) -> URL? {
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path) { return dir }
        let subs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return subs.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }
    }

    private struct InstallError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    // MARK: Delegate

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        Browser.all.filter { !$0.isPrivate }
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
        Browser.all.forEach { $0.refreshExtensionButtons() }
    }
}
