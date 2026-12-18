import AppKit

/// The dropdown under the address bar: search, history matches and search-engine suggestions.
@MainActor
final class Suggestions: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Item {
        enum Kind { case search, history, suggestion, url, tab }
        let kind: Kind
        let title: String
        let detail: String
        let url: URL
    }

    var onPick: ((Item) -> Void)?
    private(set) var items: [Item] = []
    private let panel: SuggestionPanel
    private let table = NSTableView()
    private weak var field: NSView?
    private var task: URLSessionDataTask?
    private var lastQuery = ""

    init(field: NSView) {
        self.field = field
        panel = SuggestionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu

        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true

        let column = NSTableColumn(identifier: .init("main"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 28
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)

        table.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: background.topAnchor, constant: 5),
            table.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 5),
            table.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -5),
            table.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -5),
        ])
        panel.contentView = background
    }

    var isVisible: Bool { panel.isVisible }
    var selected: Item? { table.selectedRow >= 0 && table.selectedRow < items.count ? items[table.selectedRow] : nil }

    func update(query: String) {
        let text = query.trimmingCharacters(in: .whitespaces)
        lastQuery = text
        task?.cancel()
        guard !text.isEmpty else { hide(); return }
        let settings = SettingsStore.shared.settings

        var list: [Item] = []
        if let url = settings.resolve(text) {
            let isSearch = settings.searchURL(for: text) == url
            list.append(Item(kind: isSearch ? .search : .url, title: text,
                             detail: isSearch ? "\(settings.searchEngineName) Search" : url.absoluteString, url: url))
        }
        // Open tabs that match: picking one switches to it instead of loading it again.
        let lower = text.lowercased()
        let active = Browser.focused?.activeTab
        var tabURLs: Set<URL> = []
        for tab in Browser.all.flatMap(\.tabs) where tab !== active && tabURLs.count < 2 {
            guard let url = tab.currentURL, !tabURLs.contains(url),
                  tab.title.lowercased().contains(lower) || url.absoluteString.lowercased().contains(lower) else { continue }
            tabURLs.insert(url)
            list.append(Item(kind: .tab, title: tab.title, detail: "Switch to tab", url: url))
        }
        if let keyword = settings.keywordSearch(text), !list.isEmpty {
            list[0] = Item(kind: .search, title: text, detail: "\(keyword.name) Search", url: keyword.url)
        }
        for entry in History.shared.search(text, limit: 4) where !tabURLs.contains(URL(string: entry.url) ?? URL(fileURLWithPath: "/")) {
            guard let url = URL(string: entry.url) else { continue }
            list.append(Item(kind: .history, title: entry.title.isEmpty ? entry.url : entry.title, detail: entry.url, url: url))
        }
        show(list)

        // Live suggestions from the search engine, like Chrome and Firefox. Off in Settings, General.
        guard settings.searchSuggestions, settings.searchEngine != .custom,
              let api = suggestURL(text, engine: settings.searchEngine) else { return }
        task = URLSession.shared.dataTask(with: api) { [weak self] data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  json.count > 1, let phrases = json[1] as? [String] else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.lastQuery == text else { return }
                    let extra = phrases.prefix(5).filter { $0.lowercased() != text.lowercased() }.compactMap { phrase in
                        settings.searchURL(for: phrase).map { Item(kind: .suggestion, title: phrase, detail: "", url: $0) }
                    }
                    let base = self.items.filter { $0.kind != .suggestion }
                    self.show(Array(base.prefix(1)) + extra + base.dropFirst())
                }
            }
        }
        task?.resume()
    }

    func moveSelection(_ step: Int) {
        guard !items.isEmpty else { return }
        let next = max(0, min(items.count - 1, table.selectedRow + step))
        table.selectRowIndexes([next], byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    func hide() {
        task?.cancel()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        items = []
    }

    private func show(_ list: [Item]) {
        items = list
        table.reloadData()
        guard let field, let window = field.window, !list.isEmpty else { hide(); return }
        table.selectRowIndexes([0], byExtendingSelection: false)
        let fieldRect = window.convertToScreen(field.convert(field.bounds, to: nil))
        let height = CGFloat(list.count) * (table.rowHeight + 2) + 10
        panel.setFrame(NSRect(x: fieldRect.minX, y: fieldRect.minY - height - 6, width: fieldRect.width, height: height), display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    private func suggestURL(_ text: String, engine: Settings.SearchEngine) -> URL? {
        let q = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        switch engine {
        case .google: return URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&q=\(q)")
        case .duckduckgo: return URL(string: "https://duckduckgo.com/ac/?type=list&q=\(q)")
        case .bing: return URL(string: "https://api.bing.com/osjson.aspx?query=\(q)")
        case .brave: return URL(string: "https://search.brave.com/api/suggest?q=\(q)")
        case .custom: return nil
        }
    }

    @objc private func clicked() {
        if let item = selected { onPick?(item) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let icon = NSImageView()
        icon.imageScaling = .scaleNone
        switch item.kind {
        case .search, .suggestion: icon.image = Icons.symbol("magnifyingglass", pointSize: 13)
        case .url: icon.image = Icons.symbol("globe", pointSize: 13)
        case .tab: icon.image = Icons.symbol("square.on.square", pointSize: 13)
        case .history: icon.image = Icons.fit(Favicons.cached(for: item.url)) ?? Icons.symbol("clock", pointSize: 13)
        }
        icon.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: item.title)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let detail = NSTextField(labelWithString: item.detail.isEmpty ? "" : "—  " + item.detail)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        let row = NSStackView(views: [icon, title, detail])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        icon.widthAnchor.constraint(equalToConstant: Icons.size).isActive = true
        icon.heightAnchor.constraint(equalToConstant: Icons.size).isActive = true
        return row
    }
}

private final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
