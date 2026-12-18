import Foundation

/// New Tab shortcuts: ones you added, then your most visited sites, minus ones you removed.
/// Saved in shortcuts.json.
@MainActor
final class Shortcuts {
    static let shared = Shortcuts()
    static let limit = 10

    struct Item: Codable, Equatable {
        var title: String
        var url: URL
    }

    private struct Store: Codable {
        var added: [Item] = []
        var removed: [String] = []
    }

    private var store: Store
    private static var file: URL { Settings.dir.appendingPathComponent("shortcuts.json") }

    private init() {
        store = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode(Store.self, from: $0) } ?? Store()
    }

    func list() -> [Item] {
        var items = store.added
        let removed = Set(store.removed)
        for site in History.shared.topSites(limit: Self.limit * 2) where items.count < Self.limit {
            guard let url = URL(string: site.url), !removed.contains(site.url),
                  !items.contains(where: { $0.url.host() == url.host() }) else { continue }
            var host = url.host() ?? site.url
            if host.hasPrefix("www.") { host.removeFirst(4) }
            items.append(Item(title: site.title.isEmpty ? host : site.title, url: url))
        }
        return Array(items.prefix(Self.limit))
    }

    func add(title: String, url: URL) {
        store.added.removeAll { $0.url == url }
        store.removed.removeAll { $0 == url.absoluteString }
        store.added.append(Item(title: title, url: url))
        save()
    }

    func remove(_ url: URL) {
        store.added.removeAll { $0.url == url }
        if !store.removed.contains(url.absoluteString) { store.removed.append(url.absoluteString) }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(store) { try? data.write(to: Self.file, options: .atomic) }
    }
}
