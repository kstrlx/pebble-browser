import AppKit
import Combine
import SQLite3
import WebKit

// MARK: - History

/// Browsing history in a small SQLite file (history.sqlite). One row per URL.
@MainActor
final class History {
    static let shared = History()

    struct Entry { let url: String; let title: String; let visits: Int; let last: Date }

    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private init() {
        let path = Settings.dir.appendingPathComponent("history.sqlite").path
        guard sqlite3_open(path, &db) == SQLITE_OK else { db = nil; return }
        exec("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS visits(url TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '',
                                              visits INTEGER NOT NULL DEFAULT 1, last REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS visits_last ON visits(last);
            """)
    }

    func record(_ url: URL, title: String?) {
        guard let scheme = url.scheme, scheme == "http" || scheme == "https" else { return }
        run("""
            INSERT INTO visits(url, title, visits, last) VALUES(?, ?, 1, ?)
            ON CONFLICT(url) DO UPDATE SET visits = visits + 1, last = excluded.last,
                title = CASE WHEN excluded.title = '' THEN title ELSE excluded.title END
            """, [url.absoluteString, title ?? "", Date().timeIntervalSince1970])
    }

    func updateTitle(_ url: URL, title: String) {
        run("UPDATE visits SET title = ? WHERE url = ?", [title, url.absoluteString])
    }

    func search(_ text: String, limit: Int) -> [Entry] {
        let like = "%" + text.replacingOccurrences(of: "%", with: "") + "%"
        return query("""
            SELECT url, title, visits, last FROM visits WHERE url LIKE ? OR title LIKE ?
            ORDER BY (url LIKE ?) DESC, visits DESC, last DESC LIMIT ?
            """, [like, like, "%://" + text + "%", limit])
    }

    /// The best inline completion for what's been typed: a visited site's domain starting
    /// with it ("yo" -> "youtube.com"), or a visited address starting with it once there's a "/".
    func completion(for typed: String) -> String? {
        let text = typed.lowercased()
        guard !text.isEmpty, !text.contains(" "), !text.contains("://") else { return nil }
        let like = "%://" + text.replacingOccurrences(of: "%", with: "") + "%"
        let likeWWW = "%://www." + text.replacingOccurrences(of: "%", with: "") + "%"
        for entry in query("SELECT url, title, visits, last FROM visits WHERE url LIKE ? OR url LIKE ? ORDER BY visits DESC, last DESC LIMIT 50",
                           [like, likeWWW]) {
            guard let url = URL(string: entry.url), var host = url.host()?.lowercased() else { continue }
            if host.hasPrefix("www.") && !text.hasPrefix("www.") { host.removeFirst(4) }
            if !text.contains("/") {
                if host.hasPrefix(text) { return typed + host.dropFirst(text.count) }
            } else {
                let full = host + url.path()
                if full.lowercased().hasPrefix(text) { return typed + full.dropFirst(text.count) }
            }
        }
        return nil
    }

    func recent(limit: Int) -> [Entry] {
        query("SELECT url, title, visits, last FROM visits ORDER BY last DESC LIMIT ?", [limit])
    }

    func topSites(limit: Int) -> [Entry] {
        // One entry per site: its most visited page.
        query("""
            SELECT url, title, MAX(visits), last FROM visits
            GROUP BY substr(url, 1, instr(substr(url, 9), '/') + 8)
            ORDER BY MAX(visits) DESC LIMIT ?
            """, [limit])
    }

    func clear() { exec("DELETE FROM visits; VACUUM;") }

    func delete(_ url: String) { run("DELETE FROM visits WHERE url = ?", [url]) }

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func prepare(_ sql: String, _ args: [Any]) -> OpaquePointer? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        for (i, arg) in args.enumerated() {
            let index = Int32(i + 1)
            switch arg {
            case let s as String: sqlite3_bind_text(stmt, index, s, -1, transient)
            case let d as Double: sqlite3_bind_double(stmt, index, d)
            case let n as Int: sqlite3_bind_int64(stmt, index, Int64(n))
            default: sqlite3_bind_null(stmt, index)
            }
        }
        return stmt
    }

    private func run(_ sql: String, _ args: [Any]) {
        guard let stmt = prepare(sql, args) else { return }
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
    }

    private func query(_ sql: String, _ args: [Any]) -> [Entry] {
        guard let stmt = prepare(sql, args) else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [Entry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let url = String(cString: sqlite3_column_text(stmt, 0))
            let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            rows.append(Entry(url: url, title: title, visits: Int(sqlite3_column_int64(stmt, 2)),
                              last: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))))
        }
        return rows
    }
}

// MARK: - Bookmarks

struct Bookmark: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var url: String
}

/// Bookmarks in bookmarks.json. All of them show on the bookmarks bar, in order.
@MainActor
final class Bookmarks: ObservableObject {
    static let shared = Bookmarks()
    private static var file: URL { Settings.dir.appendingPathComponent("bookmarks.json") }

    @Published var items: [Bookmark] {
        didSet {
            guard items != oldValue else { return }
            if let data = try? JSONEncoder().encode(items) { try? data.write(to: Self.file, options: .atomic) }
            NotificationCenter.default.post(name: .bookmarksChanged, object: nil)
        }
    }

    private init() {
        items = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode([Bookmark].self, from: $0) } ?? []
    }

    func contains(_ url: URL?) -> Bool {
        guard let url else { return false }
        return items.contains { $0.url == url.absoluteString }
    }

    func toggle(url: URL, title: String) {
        if let i = items.firstIndex(where: { $0.url == url.absoluteString }) {
            items.remove(at: i)
        } else {
            items.append(Bookmark(title: title.isEmpty ? (url.host() ?? url.absoluteString) : title, url: url.absoluteString))
        }
    }
}

// MARK: - Favicons

/// Site icons, kept per host in memory and in Favicons/ on disk.
@MainActor
enum Favicons {
    private static var cache: [String: NSImage] = [:]
    private static var loading: Set<String> = []

    /// Drops icons held in memory (they reload from disk when needed). Used under memory pressure.
    static func trim() { cache.removeAll() }

    static func cached(for url: URL?) -> NSImage? {
        guard let host = url?.host() else { return nil }
        if let image = cache[host] { return image }
        let file = Settings.dir.appendingPathComponent("Favicons/\(host).png")
        guard let image = NSImage(contentsOf: file) else { return nil }
        image.size = NSSize(width: 16, height: 16)
        cache[host] = image
        return image
    }

    /// Finds the page's icon link (or /favicon.ico), downloads it once per host.
    static func fetch(from webView: WKWebView, done: @escaping @MainActor (NSImage) -> Void) {
        guard let host = webView.url?.host(), !loading.contains(host) else { return }
        if let image = cached(for: webView.url) { done(image); return }
        let js = """
        (function(){var l=[].slice.call(document.querySelectorAll('link[rel~="icon"],link[rel="shortcut icon"]'));
        var b=l.filter(function(x){return /(^|\\s)(16|32)x/.test((x.sizes&&x.sizes.value)||'')})[0]||l[0];
        return b?b.href:location.origin+'/favicon.ico'})()
        """
        loading.insert(host)
        webView.evaluateJavaScript(js) { result, _ in
            MainActor.assumeIsolated {
                guard let href = result as? String, let iconURL = URL(string: href) else { loading.remove(host); return }
                var request = URLRequest(url: iconURL)
                request.timeoutInterval = 10
                URLSession.shared.dataTask(with: request) { data, _, _ in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            loading.remove(host)
                            guard let data, data.count < 512_000, let image = NSImage(data: data) else { return }
                            image.size = NSSize(width: 16, height: 16)
                            cache[host] = image
                            if let png = image.pngData {
                                try? png.write(to: Settings.dir.appendingPathComponent("Favicons/\(host).png"))
                            }
                            done(image)
                        }
                    }
                }.resume()
            }
        }
    }
}

private extension NSImage {
    var pngData: Data? {
        let target = NSSize(width: 32, height: 32)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: NSRect(origin: .zero, size: target))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

// MARK: - Per-site zoom

/// Zoom levels you set per site, in zoom.json. Sites not listed use the default zoom.
@MainActor
enum SiteZoom {
    private static var file: URL { Settings.dir.appendingPathComponent("zoom.json") }
    private static var levels: [String: Double] = {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
    }()

    static func level(for url: URL?) -> Double {
        url?.host().flatMap { levels[$0] } ?? SettingsStore.shared.settings.defaultZoom
    }

    static func set(_ level: Double, for url: URL?) {
        guard let host = url?.host() else { return }
        levels[host] = abs(level - SettingsStore.shared.settings.defaultZoom) < 0.01 ? nil : level
        if let data = try? JSONEncoder().encode(levels) { try? data.write(to: file, options: .atomic) }
    }
}

// MARK: - Clean links

enum CleanLink {
    /// Removes tracking parameters (utm_*, fbclid, gclid and similar) from a link.
    static func clean(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.queryItems else { return url }
        let tracking: Set<String> = ["fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "mc_cid", "mc_eid", "igshid",
                                     "yclid", "_hsenc", "_hsmi", "ref_src", "si", "spm", "vero_id", "oly_enc_id", "oly_anon_id"]
        let kept = items.filter { !$0.name.lowercased().hasPrefix("utm_") && !tracking.contains($0.name.lowercased()) }
        parts.queryItems = kept.isEmpty ? nil : kept
        return parts.url ?? url
    }
}
