import AppKit
import Combine

/// One side (light or dark) of a colour theme, as hex strings. Same keys as the Pebble Firefox add-on.
struct ThemeColors: Codable, Equatable {
    var bg: String
    var raised: String
    var fg: String
    var field: String
    var menu: String
    var accent: String
}

struct ColorTheme {
    let key: String
    let name: String
    let light: ThemeColors
    let dark: ThemeColors
}

/// User settings, saved to ~/Library/Application Support/PebbleBrowser/settings.json and edited
/// in the Settings window. The look options match the Pebble Firefox add-on.
struct Settings: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable { case light, dark, auto }
    enum Layout: String, Codable, CaseIterable { case standard, tabsBelow, oneRow, autoHide }
    enum TabStyle: String, Codable, CaseIterable { case pill, underline, connected, segmented }
    enum Corners: String, Codable, CaseIterable { case square, small, medium, large }
    enum Density: String, Codable, CaseIterable { case compact, normal, roomy }
    enum WindowButtons: String, Codable, CaseIterable { case macOS, gnome, system }
    enum SearchEngine: String, Codable, CaseIterable { case google, duckduckgo, bing, brave, custom }

    // Appearance
    var mode: Mode = .auto
    var colorTheme = "pebble"
    /// nil = the theme's own accent.
    var accent: String? = nil
    var custom = CustomColors()

    // Tabs
    var tabStyle: TabStyle = .pill
    var closeOnHover = false
    var centerTabs = false
    var fillTabs = false
    /// Tabs run down the left side of the window.
    var verticalTabs = false
    var verticalTabsWidth: Double = 220
    var showFavicons = true

    // Toolbar
    var layout: Layout = .standard
    var centerURL = false
    var hideDisabledNav = false
    var showHomeButton = false
    var showBookmarksBar = true
    /// Extensions pinned off the toolbar (still in the puzzle-piece menu).
    var hiddenExtensions: [String] = []
    /// Installed extensions that are switched off and not loaded.
    var disabledExtensions: [String] = []
    var bookmarksOnNewTab = true

    // Window
    var corners: Corners = .medium
    var density: Density = .normal
    var windowButtons: WindowButtons = .system
    var windowButtonsOnRight = false

    // General
    var homePage = "https://www.google.com"
    var searchEngine: SearchEngine = .google
    var customSearchURL = "https://www.google.com/search?q=%s"
    var searchSuggestions = true
    /// Load sites over HTTPS; warn before falling back to an insecure connection.
    var httpsOnly = false
    /// Delete history, cookies and site data every time Pebble quits.
    var clearOnQuit = false
    /// Show the shortcut tiles on the New Tab page.
    var showShortcuts = true
    var restoreSession = true
    var defaultZoom: Double = 1.0
    /// Check GitHub for a newer Pebble once a day and offer to install it.
    var autoUpdate = true
    var skippedVersion = ""

    // Performance
    /// Background tabs idle this long are unloaded (their page process exits).
    var unloadAfterMinutes: Double = 10
    /// Most tabs kept loaded at once, counting the active one.
    var maxLiveTabs = 6
    var blockAutoplay = true

    struct CustomColors: Codable, Equatable {
        var light = Settings.themes[0].light
        var dark = Settings.themes[0].dark
    }

    // MARK: Themes (same colours as the Pebble Firefox add-on)

    static let themes: [ColorTheme] = [
        ColorTheme(key: "pebble", name: "Pebble",
                   light: .init(bg: "#ebebed", raised: "#ffffff", fg: "#2e2e33", field: "#dcdce0", menu: "#ffffff", accent: "#3584e4"),
                   dark: .init(bg: "#1e1e21", raised: "#2e2e33", fg: "#e8e8ea", field: "#2a2a2e", menu: "#2a2a2e", accent: "#78aeed")),
        ColorTheme(key: "graphite", name: "Graphite",
                   light: .init(bg: "#e2e2e2", raised: "#f7f7f7", fg: "#1f1f1f", field: "#d3d3d3", menu: "#f7f7f7", accent: "#5e5e5e"),
                   dark: .init(bg: "#161616", raised: "#262626", fg: "#ededed", field: "#222222", menu: "#1f1f1f", accent: "#a8a8a8")),
        ColorTheme(key: "sand", name: "Sand",
                   light: .init(bg: "#eee8df", raised: "#fbf8f3", fg: "#3b3128", field: "#e2d9cc", menu: "#fbf8f3", accent: "#c26a2e"),
                   dark: .init(bg: "#221e19", raised: "#332c25", fg: "#efe5d8", field: "#2c2620", menu: "#2a241e", accent: "#e09a5f")),
        ColorTheme(key: "sage", name: "Sage",
                   light: .init(bg: "#e4ebe4", raised: "#f6faf6", fg: "#22332a", field: "#d5dfd6", menu: "#f6faf6", accent: "#3a8a4f"),
                   dark: .init(bg: "#151d18", raised: "#223028", fg: "#dce9e0", field: "#1d2821", menu: "#1b251f", accent: "#6cc488")),
        ColorTheme(key: "ocean", name: "Ocean",
                   light: .init(bg: "#e3ebf3", raised: "#f7fafd", fg: "#1f2f40", field: "#d2dde9", menu: "#f7fafd", accent: "#1c71d8"),
                   dark: .init(bg: "#111a24", raised: "#1d2a38", fg: "#dbe6f2", field: "#18232f", menu: "#16212c", accent: "#62a0ea")),
        ColorTheme(key: "rose", name: "Rose",
                   light: .init(bg: "#f1e6ea", raised: "#fdf7f9", fg: "#3d2a31", field: "#e6d6dc", menu: "#fdf7f9", accent: "#c64f7f"),
                   dark: .init(bg: "#221a1d", raised: "#33272c", fg: "#f2e2e8", field: "#2b2125", menu: "#2a2024", accent: "#ee8fb5")),
        ColorTheme(key: "lavender", name: "Lavender",
                   light: .init(bg: "#eae7f3", raised: "#faf9fe", fg: "#2f2a40", field: "#dcd8ea", menu: "#faf9fe", accent: "#7a5cc8"),
                   dark: .init(bg: "#1b1924", raised: "#2a2737", fg: "#e7e3f5", field: "#23202e", menu: "#221f2d", accent: "#b39cf2")),
        ColorTheme(key: "midnight", name: "Midnight",
                   light: .init(bg: "#e4e4e4", raised: "#ffffff", fg: "#111111", field: "#d6d6d6", menu: "#ffffff", accent: "#2563eb"),
                   dark: .init(bg: "#000000", raised: "#151515", fg: "#f2f2f2", field: "#111111", menu: "#0d0d0d", accent: "#5b8cff")),
    ]

    /// (name, hex). nil = use the theme's accent.
    static let accents: [(name: String, hex: String?)] = [
        ("Theme", nil), ("Blue", "#3584e4"), ("Teal", "#2190a4"), ("Green", "#3a944a"), ("Yellow", "#c88800"),
        ("Orange", "#e66100"), ("Red", "#e01b24"), ("Pink", "#d56199"), ("Purple", "#9141ac"), ("Slate", "#6f8396"),
    ]

    /// The colours in use for light or dark, with the accent override applied.
    func palette(dark: Bool) -> ThemeColors {
        var p: ThemeColors
        if colorTheme == "custom" {
            p = dark ? custom.dark : custom.light
        } else {
            let theme = Self.themes.first { $0.key == colorTheme } ?? Self.themes[0]
            p = dark ? theme.dark : theme.light
        }
        if let accent, Hex.valid(accent) { p.accent = dark ? Hex.mix(accent, "#ffffff", 0.18) : accent }
        return p
    }

    // MARK: Search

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
        case .custom: "the web"
        }
    }

    /// Address-bar keywords: "yt cats" searches YouTube, "wiki pebble" searches Wikipedia.
    static let keywords: [(key: String, name: String, url: String)] = [
        ("yt", "YouTube", "https://www.youtube.com/results?search_query=%s"),
        ("wiki", "Wikipedia", "https://en.wikipedia.org/w/index.php?search=%s"),
        ("gh", "GitHub", "https://github.com/search?q=%s"),
        ("reddit", "Reddit", "https://www.reddit.com/search/?q=%s"),
        ("maps", "Google Maps", "https://www.google.com/maps/search/%s"),
        ("img", "Google Images", "https://www.google.com/search?tbm=isch&q=%s"),
    ]

    /// The keyword search for input like "yt cats", if it starts with a keyword.
    func keywordSearch(_ input: String) -> (name: String, url: URL)? {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard let space = text.firstIndex(of: " ") else { return nil }
        let key = text[..<space].lowercased()
        let query = text[space...].trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let k = Self.keywords.first(where: { $0.key == key }) else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        return URL(string: k.url.replacingOccurrences(of: "%s", with: encoded)).map { (k.name, $0) }
    }

    /// Turns address-bar input into a URL: a full URL, a bare domain, a keyword search, or a search.
    func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if let keyword = keywordSearch(text) { return keyword.url }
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

    // MARK: Files

    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PebbleBrowser", isDirectory: true)
        for sub in ["", "UserScripts", "Favicons"] {
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        return dir
    }()

    static var file: URL { dir.appendingPathComponent("settings.json") }

    static func load() -> Settings {
        var s = (try? Data(contentsOf: file)).flatMap(decode) ?? Settings()
        // Windows always use the native macOS buttons now (Pebble draws its own only in full screen).
        s.windowButtons = .system
        s.windowButtonsOnRight = false
        return s
    }

    /// Reads settings JSON. Missing or broken keys fall back to defaults, so old files and
    /// hand-edited files still load.
    static func decode(_ data: Data) -> Settings? {
        guard let user = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let baseData = try? JSONEncoder().encode(Settings()),
              var merged = try? JSONSerialization.jsonObject(with: baseData) as? [String: Any]
        else { return nil }
        for (key, value) in user where merged[key] != nil {
            var trial = merged
            trial[key] = value
            // Keep a key only if it decodes, so one bad value doesn't reset everything.
            if let d = try? JSONSerialization.data(withJSONObject: trial), (try? JSONDecoder().decode(Settings.self, from: d)) != nil {
                merged = trial
            }
        }
        guard let d = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
        var s = try? JSONDecoder().decode(Settings.self, from: d)
        if let accent = s?.accent, !Hex.valid(accent) { s?.accent = nil }
        return s
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(self)
    }

    func save() {
        if let data = encoded() { try? data.write(to: Self.file, options: .atomic) }
    }
}

enum Hex {
    static func valid(_ s: String) -> Bool {
        s.count == 7 && s.hasPrefix("#") && UInt32(s.dropFirst(), radix: 16) != nil
    }

    static func rgb(_ s: String) -> (CGFloat, CGFloat, CGFloat) {
        let n = UInt32(s.dropFirst(), radix: 16) ?? 0
        return (CGFloat((n >> 16) & 255) / 255, CGFloat((n >> 8) & 255) / 255, CGFloat(n & 255) / 255)
    }

    static func color(_ s: String) -> NSColor {
        let (r, g, b) = rgb(s)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    static func mix(_ a: String, _ b: String, _ t: CGFloat) -> String {
        let x = rgb(a), y = rgb(b)
        let c = { (p: CGFloat, q: CGFloat) in Int(((p * (1 - t) + q * t) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", c(x.0, y.0), c(x.1, y.1), c(x.2, y.2))
    }

    static func string(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        return String(format: "#%02x%02x%02x", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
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
            Look.update(settings)
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
    }

    private init() {
        settings = Settings.load()
        settings.save()   // writes any new keys so the file shows every option
        Look.update(settings)
    }
}
