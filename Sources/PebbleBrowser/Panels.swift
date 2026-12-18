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
