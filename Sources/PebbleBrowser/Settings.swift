import Foundation

/// User settings, read from ~/Library/Application Support/PebbleBrowser/settings.json.
/// Missing keys fall back to the defaults below, so the file only needs the keys you change.
struct Settings: Codable {
    var homePage = ""
    var searchURL = "https://www.google.com/search?q=%s"
    /// Background tabs idle this long are unloaded (their page process exits).
    var unloadAfterMinutes: Double = 10
    /// Most tabs kept loaded at once, counting the active one.
    var maxLiveTabs = 6
    var blockAutoplay = true

    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("PebbleBrowser", isDirectory: true)
        for sub in ["", "Extensions", "UserScripts"] {
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        return dir
    }()

    static var file: URL { dir.appendingPathComponent("settings.json") }

    static func load() -> Settings {
        let defaults = Settings()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? Data(contentsOf: file),
              let user = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let baseData = try? encoder.encode(defaults),
              var merged = try? JSONSerialization.jsonObject(with: baseData) as? [String: Any]
        else {
            if !FileManager.default.fileExists(atPath: file.path), let data = try? encoder.encode(defaults) {
                try? data.write(to: file)
            }
            return defaults
        }
        merged.merge(user) { _, new in new }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              let settings = try? JSONDecoder().decode(Settings.self, from: mergedData)
        else {
            NSLog("PebbleBrowser: settings.json has a bad value, using defaults")
            return defaults
        }
        return settings
    }

    /// Turns address-bar input into a URL: a full URL, a bare domain, or a search.
    func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if text.contains("://"), let url = URL(string: text) { return url }
        if !text.contains(" ") {
            if text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1") { return URL(string: "http://" + text) }
            if text.contains("."), let url = URL(string: "https://" + text), url.host() != nil { return url }
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        let query = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        return URL(string: searchURL.replacingOccurrences(of: "%s", with: query))
    }
}
