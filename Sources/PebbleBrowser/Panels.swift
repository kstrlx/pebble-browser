import AppKit
import SwiftUI

/// ⇧⌘A: find an open tab in any window by title or address.
struct TabSearchView: View {
    let open: (Browser, Tab) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    private var matches: [(Browser, Tab)] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        return Browser.all.flatMap { b in b.tabs.map { (b, $0) } }.filter { _, tab in
            q.isEmpty || tab.title.lowercased().contains(q) || (tab.currentURL?.absoluteString.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search tabs", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { if let first = matches.first { open(first.0, first.1) } }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.offset) { _, match in
                        TabSearchRow(tab: match.1) { open(match.0, match.1) }
                    }
                    if matches.isEmpty { Text("No matching tabs").foregroundStyle(.secondary).padding(12) }
                }
            }
            .frame(maxHeight: 360)
        }
        .padding(12)
        .frame(width: 380)
        .onAppear { focused = true }
    }
}

private struct TabSearchRow: View {
    let tab: Tab
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(nsImage: Icons.fit(tab.favicon) ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)!)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.title).lineLimit(1)
                    if let url = tab.currentURL {
                        Text(AddressBar.short(url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if tab.isPinned { Image(systemName: "pin.fill").foregroundStyle(.secondary).font(.caption) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Color.primary.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// ⌘/: every keyboard shortcut, read from the menu bar so it's always current.
@MainActor
enum ShortcutsSheet {
    private static var window: NSWindow?

    static func show() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let groups: [(String, [(String, String)])] = (NSApp.mainMenu?.items ?? []).dropFirst().compactMap { top in
            let rows = (top.submenu?.items ?? []).compactMap { item -> (String, String)? in
                guard !item.keyEquivalent.isEmpty, !item.isHidden, !item.isAlternate else { return nil }
                return (item.title, keys(item))
            }
            return rows.isEmpty ? nil : (top.title, rows)
        }
        let view = ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.0).font(.headline)
                        ForEach(group.1, id: \.0) { row in
                            HStack {
                                Text(row.0)
                                Spacer()
                                Text(row.1).font(.system(.body, design: .rounded)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(24)
        }
        .frame(width: 420, height: 560)
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = "Keyboard Shortcuts"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
    }

    private static func keys(_ item: NSMenuItem) -> String {
        let m = item.keyEquivalentModifierMask
        var s = ""
        if m.contains(.control) { s += "⌃" }
        if m.contains(.option) { s += "⌥" }
        let key = item.keyEquivalent
        let shifted = key != key.lowercased()
        if m.contains(.shift) || shifted { s += "⇧" }
        if m.contains(.command) { s += "⌘" }
        switch key {
        case String(UnicodeScalar(NSRightArrowFunctionKey)!): return s + "→"
        case String(UnicodeScalar(NSLeftArrowFunctionKey)!): return s + "←"
        default: return s + key.uppercased()
        }
    }
}

// MARK: - Main menu panel

/// The ☰ button's panel, drawn in Pebble's own colours instead of a system menu.
struct MenuPanel: View {
    let browser: Browser
    let close: () -> Void
    @State private var zoom: Int

    init(browser: Browser, close: @escaping () -> Void) {
        self.browser = browser
        self.close = close
        _zoom = State(initialValue: browser.zoomPercent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("New Tab", "plus.square.on.square", "⌘T") { browser.newTab(nil) }
            row("New Window", "macwindow.badge.plus", "⌘N") { browser.newWindow(nil) }
            row("New Private Window", "eye.slash", "⇧⌘N") { browser.newPrivateWindow(nil) }
            divider
            header("History")
            row("Open History", "clock", "⌘Y") { HistoryWindow.show() }
            row("Reopen Closed Tab", "arrow.uturn.backward", "⇧⌘T", disabled: browser.recentlyClosed.isEmpty) {
                browser.reopenClosedTab(nil)
            }
            ForEach(browser.recentlyClosed.prefix(8), id: \.index) { closed in
                pageRow(closed.title, url: closed.url) { browser.reopenClosed(at: closed.index) }
            }
            divider
            row("Bookmarks", "bookmark") { SettingsWindow.show(.bookmarks) }
            row(browser.settings.showBookmarksBar ? "Hide Bookmarks Bar" : "Show Bookmarks Bar", "menubar.rectangle", "⇧⌘B") {
                browser.toggleBookmarksBar(nil)
            }
            row("Downloads", "arrow.down.circle") { NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) }
            divider
            zoomRow
            row("Find in Page…", "doc.text.magnifyingglass", "⌘F") { browser.findInPage(nil) }
            row("Print…", "printer", "⌘P") { browser.printPage(nil) }
            divider
            row("Appearance", "paintpalette") { SettingsWindow.show(.appearance) }
            row("Settings", "gearshape", "⌘,") { SettingsWindow.show(.general) }
        }
        .padding(6)
        .frame(width: 280)
        .background(Color(nsColor: Look.menu))
    }

    private var divider: some View {
        Rectangle().fill(Color(nsColor: Look.divider)).frame(height: 1).padding(.vertical, 5).padding(.horizontal, 6)
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(nsColor: Look.fgSecondary))
            .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 3)
    }

    private func row(_ title: String, _ symbol: String, _ keys: String = "", disabled: Bool = false,
                     _ action: @escaping () -> Void) -> some View {
        MenuPanelRow(disabled: disabled, action: { close(); action() }) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(Color(nsColor: Look.fgSecondary))
            Text(title)
            Spacer(minLength: 8)
            Text(keys).foregroundStyle(Color(nsColor: Look.fgTertiary))
        }
    }

    private func pageRow(_ title: String, url: URL?, _ action: @escaping () -> Void) -> some View {
        MenuPanelRow(disabled: false, action: { close(); action() }) {
            Group {
                if let icon = Icons.fit(Favicons.cached(for: url)) { Image(nsImage: icon) }
                else { Image(systemName: "globe").foregroundStyle(Color(nsColor: Look.fgSecondary)) }
            }
            .frame(width: 18)
            Text(title.isEmpty ? (url?.absoluteString ?? "Untitled") : title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
    }

    private var zoomRow: some View {
        HStack(spacing: 4) {
            Image(systemName: "plus.magnifyingglass").frame(width: 18).foregroundStyle(Color(nsColor: Look.fgSecondary))
            Text("Zoom")
            Spacer()
            ZoomButton(symbol: "minus") { browser.zoomOut(nil); zoom = browser.zoomPercent }
            Button { browser.zoomReset(nil); zoom = browser.zoomPercent } label: {
                Text("\(zoom)%").monospacedDigit().frame(width: 46)
            }
            .buttonStyle(.plain)
            .help("Reset zoom")
            ZoomButton(symbol: "plus") { browser.zoomIn(nil); zoom = browser.zoomPercent }
        }
        .font(.system(size: 13))
        .foregroundStyle(Color(nsColor: Look.fg))
        .padding(.horizontal, 10).frame(height: 30)
    }
}

private struct MenuPanelRow<Content: View>: View {
    let disabled: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8, content: content)
                .font(.system(size: 13))
                .foregroundStyle(Color(nsColor: Look.fg))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering && !disabled ? Color(nsColor: Look.hover) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
    }
}

private struct ZoomButton: View {
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: hovering ? Look.pressed : Look.hover)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - History window

/// ⌘Y: every page you've visited, searchable, with per-page delete.
@MainActor
enum HistoryWindow {
    private static var window: NSWindow?

    static func show() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentViewController: NSHostingController(rootView: HistoryList()))
        w.title = "History"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 640, height: 620))
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("PebbleHistory")
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
    }
}

private struct HistoryList: View {
    @State private var query = ""
    @State private var entries: [History.Entry] = []
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search history", text: $query).textFieldStyle(.roundedBorder)
                Button("Clear History…") { confirmClear = true }
            }
            .padding(12)
            Divider()
            List {
                ForEach(groups, id: \.0) { day, items in
                    Section(day) {
                        ForEach(items, id: \.url) { entry in HistoryRow(entry: entry, onDelete: { delete(entry) }) }
                    }
                }
            }
            .overlay { if entries.isEmpty { Text(query.isEmpty ? "No history yet" : "No matches").foregroundStyle(.secondary) } }
        }
        .frame(minWidth: 420, minHeight: 300)
        .onAppear(perform: reload)
        .onChange(of: query) { reload() }
        .confirmationDialog("Clear all history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { History.shared.clear(); reload() }
        } message: { Text("This removes every page from your history. It can't be undone.") }
    }

    private var groups: [(String, [History.Entry])] {
        let f = DateFormatter()
        f.dateStyle = .full
        f.doesRelativeDateFormatting = true
        var out: [(String, [History.Entry])] = []
        for entry in entries {
            let day = f.string(from: entry.last)
            if out.last?.0 == day { out[out.count - 1].1.append(entry) } else { out.append((day, [entry])) }
        }
        return out
    }

    private func reload() {
        let q = query.trimmingCharacters(in: .whitespaces)
        entries = (q.isEmpty ? History.shared.recent(limit: 500) : History.shared.search(q, limit: 300))
            .sorted { $0.last > $1.last }
    }

    private func delete(_ entry: History.Entry) {
        History.shared.delete(entry.url)
        entries.removeAll { $0.url == entry.url }
    }
}

private struct HistoryRow: View {
    let entry: History.Entry
    let onDelete: () -> Void

    var body: some View {
        let url = URL(string: entry.url)
        HStack(spacing: 10) {
            Group {
                if let icon = Icons.fit(Favicons.cached(for: url)) { Image(nsImage: icon) } else { Image(systemName: "globe") }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title.isEmpty ? entry.url : entry.title).lineLimit(1)
                Text(url?.host() ?? entry.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(entry.last, style: .time).font(.caption).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard let url else { return }
            let browser = Browser.focused ?? Browser.openWindow(url: nil)
            browser.openTab(url: url)
            browser.window?.makeKeyAndOrderFront(nil)
        }
        .contextMenu {
            Button("Open in New Tab") { if let url { Browser.focused?.openTab(url: url) } }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.url, forType: .string)
            }
            Divider()
            Button("Delete from History", action: onDelete)
        }
    }
}
