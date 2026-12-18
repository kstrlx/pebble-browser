import AppKit
import SwiftUI
import WebKit

/// The Settings window (Cmd-,), with macOS-style toolbar tabs. Every change applies at once;
/// nothing needs a restart except adding or removing extensions.
@MainActor
final class SettingsWindow: NSWindowController {
    static var shared: SettingsWindow?

    static func show(extensions: [String]) {
        let controller = shared ?? SettingsWindow(extensions: extensions)
        shared = controller
        if controller.window?.isVisible == false { controller.window?.center() }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private init(extensions: [String]) {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        func pane<V: View>(_ title: String, _ symbol: String, _ view: V) {
            let host = NSHostingController(rootView: view.frame(width: 540).fixedSize(horizontal: false, vertical: true))
            host.sizingOptions = [.preferredContentSize]
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        pane("Appearance", "paintpalette", AppearancePane())
        pane("General", "gearshape", GeneralPane())
        pane("Bookmarks", "bookmark", BookmarksPane().frame(height: 360))
        pane("Performance", "gauge.with.dots.needle.33percent", PerformancePane())
        pane("Privacy", "hand.raised", PrivacyPane())
        pane("Advanced", "wrench.and.screwdriver", AdvancedPane(extensions: extensions))
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

private struct AppearancePane: View {
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        Form {
            Picker("Theme", selection: $store.settings.theme) {
                Text("Match System").tag(Settings.Theme.system)
                Text("Light").tag(Settings.Theme.light)
                Text("Dark").tag(Settings.Theme.dark)
            }
            .pickerStyle(.segmented)

            LabeledContent("Accent colour") {
                HStack(spacing: 8) {
                    ForEach(Settings.accents, id: \.name) { accent in
                        Circle()
                            .fill(Color(nsColor: accent.color))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.primary, lineWidth: store.settings.accent == accent.name ? 2 : 0).padding(-3))
                            .onTapGesture { store.settings.accent = accent.name }
                            .help(accent.name.capitalized)
                    }
                }
            }

            Picker("Tab size", selection: $store.settings.tabSize) {
                Text("Compact").tag(Settings.TabSize.compact)
                Text("Regular").tag(Settings.TabSize.regular)
                Text("Large").tag(Settings.TabSize.large)
            }
            .pickerStyle(.segmented)

            Toggle("See-through toolbar", isOn: $store.settings.translucentToolbar)
            Toggle("Show site icons in tabs", isOn: $store.settings.showFavicons)
            Toggle("Show bookmarks bar", isOn: $store.settings.showBookmarksBar)
            Toggle("Show home button", isOn: $store.settings.showHomeButton)

            Picker("Default page zoom", selection: $store.settings.defaultZoom) {
                ForEach([0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
            }
        }
        .formStyle(.grouped)
    }
}

private struct GeneralPane: View {
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        Form {
            TextField("Home page", text: $store.settings.homePage, prompt: Text("https://www.google.com"))
            Toggle("Reopen your tabs when Pebble starts", isOn: $store.settings.restoreSession)

            Section("Search") {
                Picker("Search engine", selection: $store.settings.searchEngine) {
                    Text("Google").tag(Settings.SearchEngine.google)
                    Text("DuckDuckGo").tag(Settings.SearchEngine.duckduckgo)
                    Text("Bing").tag(Settings.SearchEngine.bing)
                    Text("Brave Search").tag(Settings.SearchEngine.brave)
                    Text("Custom").tag(Settings.SearchEngine.custom)
                }
                if store.settings.searchEngine == .custom {
                    TextField("Search URL (%s = your search)", text: $store.settings.customSearchURL)
                }
                Toggle("Show search suggestions while typing", isOn: $store.settings.searchSuggestions)
                Text("Suggestions send what you type in the address bar to your search engine, like Chrome and Firefox do.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct BookmarksPane: View {
    @ObservedObject private var bookmarks = Bookmarks.shared

    var body: some View {
        VStack(alignment: .leading) {
            if bookmarks.items.isEmpty {
                Text("No bookmarks yet. Press ⌘D or click the star in the address bar to add one.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach($bookmarks.items) { $item in
                        HStack {
                            TextField("Name", text: $item.title).textFieldStyle(.plain)
                            Text(item.url).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Button { bookmarks.items.removeAll { $0.id == item.id } } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                        }
                    }
                    .onMove { bookmarks.items.move(fromOffsets: $0, toOffset: $1) }
                }
                Text("Drag to reorder. Click a name to rename it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PerformancePane: View {
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        Form {
            Section {
                Stepper("Unload background tabs after \(Int(store.settings.unloadAfterMinutes)) minutes",
                        value: $store.settings.unloadAfterMinutes, in: 1...120, step: 1)
                Stepper("Keep at most \(store.settings.maxLiveTabs) tabs loaded",
                        value: $store.settings.maxLiveTabs, in: 1...30)
                Toggle("Stop videos and sound from playing on their own", isOn: $store.settings.blockAutoplay)
            } footer: {
                Text("Unloaded tabs show grey titles. They use no memory and reload when you click them, keeping their history and scroll position. Tabs playing sound are never unloaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct PrivacyPane: View {
    @State private var message = ""

    var body: some View {
        Form {
            Section {
                Button("Clear History") {
                    History.shared.clear()
                    message = "History cleared."
                }
                Button("Clear Cookies and Website Data…") {
                    let alert = NSAlert()
                    alert.messageText = "Clear cookies and website data?"
                    alert.informativeText = "You'll be signed out of most websites."
                    alert.addButton(withTitle: "Clear")
                    alert.addButton(withTitle: "Cancel")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                    WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                            modifiedSince: .distantPast) {
                        message = "Cookies and website data cleared."
                    }
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
    }
}

private struct AdvancedPane: View {
    let extensions: [String]
    @State private var css = (try? String(contentsOf: Settings.dir.appendingPathComponent("user.css"), encoding: .utf8)) ?? ""
    @State private var saved = true

    var body: some View {
        Form {
            Section("Extensions") {
                if extensions.isEmpty { Text("None installed").foregroundStyle(.secondary) }
                ForEach(extensions, id: \.self) { Text($0) }
                Button("Open Extensions Folder") {
                    NSWorkspace.shared.open(Settings.dir.appendingPathComponent("Extensions"))
                }
            }
            Section("Custom CSS for every page") {
                TextEditor(text: $css)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 90)
                    .onChange(of: css) { saved = false }
                HStack {
                    Button("Apply") {
                        try? css.write(to: Settings.dir.appendingPathComponent("user.css"), atomically: true, encoding: .utf8)
                        NotificationCenter.default.post(name: .settingsChanged, object: "customizations")
                        saved = true
                    }
                    .disabled(saved)
                    Button("Open Pebble Folder") { NSWorkspace.shared.open(Settings.dir) }
                }
            }
        }
        .formStyle(.grouped)
    }
}
