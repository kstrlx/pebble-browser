import AppKit
import Combine

/// User settings, saved to ~/Library/Application Support/PebbleBrowser/settings.json.
/// Edited from the Settings window (Cmd-,). Missing keys fall back to the defaults below.
struct Settings: Codable, Equatable {
    enum Theme: String, Codable, CaseIterable { case system, light, dark }
    enum TabSize: String, Codable, CaseIterable { case compact, regular, large }
    enum SearchEngine: String, Codable, CaseIterable { case google, duckduckgo, bing, brave, custom }

    // Appearance
    var theme: Theme = .system
    var accent = "blue"
    var tabSize: TabSize = .regular
    var translucentToolbar = true
    var showFavicons = true
    var showBookmarksBar = true
    var showHomeButton = false
    var defaultZoom: Double = 1.0
    /// Extensions not pinned to the toolbar (still in the puzzle-piece menu).
    var hiddenExtensions: [String] = []

    // General
    var homePage = "https://www.google.com"
    var searchEngine: SearchEngine = .google
    var customSearchURL = "https://www.google.com/search?q=%s"
    var searchSuggestions = true
    var restoreSession = true

    // Performance
    /// Background tabs idle this long are unloaded (their page process exits).
    var unloadAfterMinutes: Double = 10
    /// Most tabs kept loaded at once, counting the active one.
    var maxLiveTabs = 6
    var blockAutoplay = true

    static let accents: [(name: String, color: NSColor)] = [
        ("blue", .systemBlue), ("purple", .systemPurple), ("pink", .systemPink), ("red", .systemRed),
        ("orange", .systemOrange), ("yellow", .systemYellow), ("green", .systemGreen), ("teal", .systemTeal),
        ("graphite", .systemGray),
    ]

    var accentColor: NSColor { Self.accents.first { $0.name == accent }?.color ?? .systemBlue }

    var tabHeight: CGFloat {
        switch tabSize { case .compact: 24; case .regular: 28; case .large: 34 }
    }

    var searchURL: String {
        switch searchEngine {
        case .google: "https://www.google.com/search?q=%s"
        case .duckduckgo: "https://duckduckgo.com/?q=%s"
        case .bing: "https://www.bing.com/search?q=%s"
        case .brave: "https://search.brave.com/search?q=%s"
        case .custom: customSearchURL
        }
    }

    var searchEngineName: String {
        switch searchEngine {
        case .google: "Google"
        case .duckduckgo: "DuckDuckGo"
        case .bing: "Bing"
        case .brave: "Brave Search"
        case .custom: "your search engine"
        }
    }

    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PebbleBrowser", isDirectory: true)
        for sub in ["", "Extensions", "UserScripts", "Favicons"] {
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        return dir
    }()

    static var file: URL { dir.appendingPathComponent("settings.json") }

    static func load() -> Settings {
        let defaults = Settings()
        guard let data = try? Data(contentsOf: file),
              let user = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let baseData = try? JSONEncoder().encode(defaults),
              var merged = try? JSONSerialization.jsonObject(with: baseData) as? [String: Any]
        else { return defaults }
        // Older settings.json files used "searchURL" for a custom engine.
        if let old = user["searchURL"] as? String, user["searchEngine"] == nil, !old.contains("google.com") {
            merged["searchEngine"] = "custom"
            merged["customSearchURL"] = old
        }
        merged.merge(user.filter { $0.key != "searchURL" }) { _, new in new }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              let settings = try? JSONDecoder().decode(Settings.self, from: mergedData)
        else {
            NSLog("PebbleBrowser: settings.json has a bad value, using defaults")
            return defaults
        }
        return settings
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) { try? data.write(to: Self.file, options: .atomic) }
    }

    /// Turns address-bar input into a URL: a full URL, a bare domain, or a search.
    func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if text.contains("://"), let url = URL(string: text) { return url }
        if text.hasPrefix("about:") || text.hasPrefix("data:") { return URL(string: text) }
        if !text.contains(" ") {
            if text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1") { return URL(string: "http://" + text) }
            if text.contains("."), !text.hasSuffix("."), let url = URL(string: "https://" + text), url.host() != nil { return url }
        }
        return searchURL(for: text)
    }

    func searchURL(for query: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        return URL(string: searchURL.replacingOccurrences(of: "%s", with: encoded))
    }
}

extension Notification.Name {
    static let settingsChanged = Notification.Name("PebbleSettingsChanged")
    static let bookmarksChanged = Notification.Name("PebbleBookmarksChanged")
}

/// The live settings. Every change is saved and applied at once.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
    }

    private init() {
        settings = Settings.load()
        settings.save()   // writes any new keys so the file shows every option
    }
}
