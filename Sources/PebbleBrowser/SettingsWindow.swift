import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// The Settings window (Cmd-,), laid out like Pebble's settings page: a sidebar of sections,
/// picture choices for looks, and plain switches for the rest. Every change applies at once.
@MainActor
final class SettingsWindow: NSWindowController {
    static var shared: SettingsWindow?

    /// Opens Settings on `page`. The window is reused, so an open window jumps to that page.
    static func show(_ page: SettingsPage = .general) {
        SettingsRouter.shared.page = page
        let controller = shared ?? SettingsWindow()
        shared = controller
        if controller.window?.isVisible == false { controller.window?.center() }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private init() {
        let host = NSHostingController(rootView: SettingsRoot())
        let window = NSWindow(contentViewController: host)
        window.title = "Pebble Settings"
        window.titleVisibility = .hidden
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.setContentSize(NSSize(width: 900, height: 640))
        window.minSize = NSSize(width: 760, height: 480)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("PebbleSettings")
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

// MARK: - Sections

/// Which Settings page is showing. Buttons around the browser set it to open a matching page.
@MainActor
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var page: SettingsPage = .general
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General", bookmarks = "Bookmarks", performance = "Performance", privacy = "Privacy"
    case appearance = "Appearance", tabs = "Tabs", toolbar = "Toolbar", window = "Window"
    case extensions = "Extensions", advanced = "Advanced", backup = "Backup"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .appearance: "circle.lefthalf.filled"
        case .tabs: "square.on.square"
        case .toolbar: "menubar.rectangle"
        case .window: "macwindow"
        case .general: "gearshape.fill"
        case .bookmarks: "bookmark.fill"
        case .performance: "gauge.with.dots.needle.67percent"
        case .privacy: "hand.raised.fill"
        case .extensions: "puzzlepiece.extension.fill"
        case .advanced: "wrench.and.screwdriver.fill"
        case .backup: "arrow.down.doc.fill"
        }
    }

    var tint: Color {
        switch self {
        case .appearance: .blue
        case .tabs: .orange
        case .toolbar: .gray
        case .window: .purple
        case .general: .gray
        case .bookmarks: .indigo
        case .performance: .teal
        case .privacy: .blue
        case .extensions: .pink
        case .advanced: .gray
        case .backup: .green
        }
    }
}

private struct SettingsRoot: View {
    @ObservedObject private var router = SettingsRouter.shared
    private var section: SettingsPage { router.page }

    var body: some View {
        NavigationSplitView {
            List(selection: $router.page) {
                Group {
                    HStack(spacing: 10) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pebble").font(.headline)
                            Text("Browser").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 8)
                    .selectionDisabled()
                }
                SwiftUI.Section("Browser") {
                    ForEach([SettingsPage.general, .bookmarks, .performance, .privacy]) { row($0) }
                }
                SwiftUI.Section("Look") {
                    ForEach([SettingsPage.appearance, .tabs, .toolbar, .window]) { row($0) }
                }
                SwiftUI.Section("More") {
                    ForEach([SettingsPage.extensions, .advanced, .backup]) { row($0) }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 210, max: 240)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(section.rawValue).font(.title2.weight(.semibold))
                    page
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row(_ s: SettingsPage) -> some View {
        Label {
            Text(s.rawValue)
        } icon: {
            Image(systemName: s.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(s.tint.gradient))
        }
        .padding(.vertical, 3)
        .tag(s)
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .appearance: AppearancePage()
        case .tabs: TabsPage()
        case .toolbar: ToolbarPage()
        case .window: WindowPage()
        case .general: GeneralPage()
        case .bookmarks: BookmarksPage()
        case .performance: PerformancePage()
        case .privacy: PrivacyPage()
        case .extensions: ExtensionsPage()
        case .advanced: AdvancedPage()
        case .backup: BackupPage()
        }
    }
}

// MARK: - Building blocks

/// A rounded group of rows with dividers between them, like Pebble's settings cards.
private struct Card<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.headline).padding(.leading, 4) }
            VStack(alignment: .leading, spacing: 0) {
                _VariadicView.Tree(DividedLayout()) { content }
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
            if let footer {
                Text(footer).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DividedLayout: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        ForEach(children) { child in
            child
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
            if child.id != children.last?.id { Divider().padding(.leading, 14) }
        }
    }
}

/// Label on the left, control on the right.
private struct Row<Control: View>: View {
    let label: String
    var detail: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
    }
}

private struct SwitchRow: View {
    let label: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        Row(label: label, detail: detail) { Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden().controlSize(.small) }
    }
}

/// A segmented picker for an enum.
private struct Segments<T: Hashable>: View {
    @Binding var value: T
    let options: [(String, T)]
    var body: some View {
        Picker("", selection: $value) {
            ForEach(options.indices, id: \.self) { i in Text(options[i].0).tag(options[i].1) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

/// A choice shown as a picture with a label under it.
private struct PictureChoice<Picture: View>: View {
    let label: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var picture: Picture

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                picture
                    .frame(width: 92, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.primary.opacity(0.12)))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                Text(label).font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(width: 104)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PictureGrid<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 110), spacing: 10)], alignment: .leading, spacing: 12) {
            content
        }
    }
}

private extension Color {
    init(hex: String) { self.init(nsColor: Hex.color(hex)) }
}

/// A tiny browser window drawn in a theme's colours, for the picture choices.
private struct MiniWindow: View {
    let colors: ThemeColors
    var layout: Settings.Layout = .standard
    var tabStyle: Settings.TabStyle = .pill

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                Color(hex: colors.bg)
                VStack(alignment: .leading, spacing: 4) {
                    switch layout {
                    case .standard: tabsRow(w); toolbarRow(w)
                    case .tabsBelow: toolbarRow(w); tabsRow(w)
                    case .oneRow:
                        HStack(spacing: 4) { field(w * 0.32); tabs(); Spacer(minLength: 0) }.frame(height: 9)
                    case .autoHide: Color.clear.frame(height: 2)
                    }
                    RoundedRectangle(cornerRadius: 4).fill(Color(hex: colors.raised))
                        .overlay(alignment: .topLeading) {
                            Capsule().fill(Color(hex: colors.accent)).frame(width: w * 0.22, height: 3).padding(7)
                        }
                }
                .padding(5)
                if layout == .autoHide {
                    Image(systemName: "chevron.compact.down").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(hex: colors.fg).opacity(0.5))
                        .frame(width: w).offset(y: 1)
                }
            }
            .frame(width: w, height: h)
        }
    }

    private func tabsRow(_ w: CGFloat) -> some View { HStack(spacing: 3) { tabs(); Spacer(minLength: 0) }.frame(height: 9) }
    private func toolbarRow(_ w: CGFloat) -> some View {
        HStack { field(w * 0.75); Spacer(minLength: 0) }.frame(height: 8)
            .padding(.vertical, tabStyle == .connected ? 2 : 0)
            .background(tabStyle == .connected ? Color(hex: colors.raised) : .clear)
    }
    private func field(_ width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(Color(hex: colors.field)).frame(width: width, height: 7)
    }

    @ViewBuilder private func tabs() -> some View {
        let raised = Color(hex: colors.raised), field = Color(hex: colors.field), accent = Color(hex: colors.accent)
        switch tabStyle {
        case .pill, .connected:
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2.5).fill(raised).frame(width: 22, height: 8)
                RoundedRectangle(cornerRadius: 2.5).fill(field).frame(width: 18, height: 5)
            }
        case .underline:
            HStack(spacing: 4) {
                VStack(spacing: 1) { RoundedRectangle(cornerRadius: 1).fill(field).frame(width: 18, height: 5); accent.frame(width: 18, height: 1.5) }
                RoundedRectangle(cornerRadius: 1).fill(field).frame(width: 18, height: 5)
            }
        case .segmented:
            HStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 2).fill(raised).frame(width: 20, height: 6)
                RoundedRectangle(cornerRadius: 2).fill(field.opacity(0.0)).frame(width: 18, height: 6)
            }
            .padding(1.5)
            .background(RoundedRectangle(cornerRadius: 3).fill(field))
        }
    }
}

/// The palette the settings pictures use: current theme, current mode.
@MainActor
private func previewColors(_ s: Settings, dark: Bool? = nil) -> ThemeColors {
    s.palette(dark: dark ?? (s.mode == .dark || (s.mode == .auto && NSApp.effectiveAppearance.isDark)))
}

// MARK: - Look pages

/// Light / Dark / Auto pictures, accent dots and the theme grid. Also used in the toolbar popover.
private struct ModePicker: View {
    @ObservedObject var store = SettingsStore.shared
    var body: some View {
        HStack(spacing: 10) {
            ForEach(Settings.Mode.allCases, id: \.self) { mode in
                PictureChoice(label: mode.rawValue.capitalized, selected: store.settings.mode == mode,
                              action: { store.settings.mode = mode }) {
                    switch mode {
                    case .light: MiniWindow(colors: store.settings.palette(dark: false))
                    case .dark: MiniWindow(colors: store.settings.palette(dark: true))
                    case .auto:
                        HStack(spacing: 0) {
                            MiniWindow(colors: store.settings.palette(dark: false))
                            MiniWindow(colors: store.settings.palette(dark: true))
                        }
                    }
                }
            }
        }
    }
}

private struct AccentPicker: View {
    @ObservedObject var store = SettingsStore.shared
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Settings.accents, id: \.name) { accent in
                let selected = store.settings.accent == accent.hex
                let fill = accent.hex.map { Color(hex: $0) } ?? Color(hex: previewColors(store.settings).accent)
                Button { store.settings.accent = accent.hex } label: {
                    ZStack {
                        Circle().fill(fill).frame(width: 18, height: 18)
                        if accent.hex == nil { Circle().fill(.white).frame(width: 6, height: 6) }
                    }
                    .padding(3)
                    .overlay(Circle().stroke(selected ? Color.primary.opacity(0.7) : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .help(accent.name == "Theme" ? "Theme colour" : accent.name)
            }
        }
    }
}

private struct ThemeGrid: View {
    @ObservedObject var store = SettingsStore.shared
    var body: some View {
        PictureGrid {
            ForEach(Settings.themes, id: \.key) { theme in
                let dark = previewColors(store.settings) == store.settings.palette(dark: true)
                PictureChoice(label: theme.name, selected: store.settings.colorTheme == theme.key,
                              action: { store.settings.colorTheme = theme.key }) {
                    MiniWindow(colors: dark ? theme.dark : theme.light)
                }
            }
            PictureChoice(label: "Custom", selected: store.settings.colorTheme == "custom",
                          action: { store.settings.colorTheme = "custom" }) {
                MiniWindow(colors: previewColors(store.settings).self == store.settings.palette(dark: true)
                           ? store.settings.custom.dark : store.settings.custom.light)
            }
        }
    }
}

private struct AppearancePage: View {
    @ObservedObject private var store = SettingsStore.shared
    @State private var editingDark = false

    var body: some View {
        Card {
            Row(label: "Appearance") { ModePicker() }
            Row(label: "Accent colour", detail: "The white dot uses the theme's own colour.") { AccentPicker() }
        }
        Card(title: "Theme") { ThemeGrid() }
        if store.settings.colorTheme == "custom" {
            Card(title: "Custom colours", footer: "Starts from Pebble's colours. Each mode has its own set.") {
                Row(label: "Editing") { Segments(value: $editingDark, options: [("Light", false), ("Dark", true)]) }
                colourRow("Window", \.bg)
                colourRow("Tabs and page", \.raised)
                colourRow("Text and icons", \.fg)
                colourRow("Address bar", \.field)
                colourRow("Menus", \.menu)
                colourRow("Accent", \.accent)
                Row(label: "Reset custom colours") {
                    Button("Reset") { store.settings.custom = Settings.CustomColors() }
                }
            }
        }
    }

    private func colourRow(_ label: String, _ key: WritableKeyPath<ThemeColors, String>) -> some View {
        let binding = Binding<Color>(
            get: { Color(hex: editingDark ? store.settings.custom.dark[keyPath: key] : store.settings.custom.light[keyPath: key]) },
            set: { color in
                let hex = Hex.string(NSColor(color))
                if editingDark { store.settings.custom.dark[keyPath: key] = hex } else { store.settings.custom.light[keyPath: key] = hex }
            })
        return Row(label: label) { ColorPicker("", selection: binding, supportsOpacity: false).labelsHidden() }
    }
}

private struct TabsPage: View {
    @ObservedObject private var store = SettingsStore.shared
    var body: some View {
        Card(title: "Tab style") {
            PictureGrid {
                ForEach(Settings.TabStyle.allCases, id: \.self) { style in
                    PictureChoice(label: style.rawValue.capitalized, selected: store.settings.tabStyle == style,
                                  action: { store.settings.tabStyle = style }) {
                        MiniWindow(colors: previewColors(store.settings), tabStyle: style)
                    }
                }
            }
        }
        Card(title: "Behaviour") {
            SwitchRow(label: "Show close buttons only on hover", isOn: $store.settings.closeOnHover)
            SwitchRow(label: "Centre tab titles", isOn: $store.settings.centerTabs)
            SwitchRow(label: "Stretch tabs to fill the bar", isOn: $store.settings.fillTabs)
            SwitchRow(label: "Show site icons", isOn: $store.settings.showFavicons)
        }
    }
}

private struct ToolbarPage: View {
    @ObservedObject private var store = SettingsStore.shared
    private let names: [Settings.Layout: String] = [.standard: "Standard", .tabsBelow: "Tabs below", .oneRow: "One row", .autoHide: "Auto-hide"]
    var body: some View {
        Card(title: "Layout", footer: "Auto-hide tucks the tabs and toolbar away. Move the mouse to the top of the window to show them.") {
            PictureGrid {
                ForEach(Settings.Layout.allCases, id: \.self) { layout in
                    PictureChoice(label: names[layout]!, selected: store.settings.layout == layout,
                                  action: { store.settings.layout = layout }) {
                        MiniWindow(colors: previewColors(store.settings), layout: layout, tabStyle: store.settings.tabStyle)
                    }
                }
            }
        }
        Card(title: "Address bar") {
            SwitchRow(label: "Centre the address", isOn: $store.settings.centerURL)
            SwitchRow(label: "Hide back and forward when there's nowhere to go", isOn: $store.settings.hideDisabledNav)
            SwitchRow(label: "Show home button", isOn: $store.settings.showHomeButton)
            SwitchRow(label: "Show bookmarks bar on pages", detail: "Only shows once you have a bookmark. ⇧⌘B",
                      isOn: $store.settings.showBookmarksBar)
            SwitchRow(label: "Show bookmarks bar on the New Tab page", isOn: $store.settings.bookmarksOnNewTab)
        }
    }
}

private struct WindowPage: View {
    @ObservedObject private var store = SettingsStore.shared
    var body: some View {
        Card {
            Row(label: "Corners") {
                Segments(value: $store.settings.corners, options: [("Square", .square), ("Small", .small), ("Medium", .medium), ("Large", .large)])
            }
            Row(label: "Spacing") {
                Segments(value: $store.settings.density, options: [("Compact", .compact), ("Normal", .normal), ("Roomy", .roomy)])
            }
        }
        Card(title: "Window buttons") {
            Row(label: "Style") {
                Segments(value: $store.settings.windowButtons, options: [("macOS", .macOS), ("GNOME", .gnome), ("System", .system)])
            }
            if store.settings.windowButtons != .system {
                SwitchRow(label: "Put window buttons on the right", isOn: $store.settings.windowButtonsOnRight)
            }
        }
    }
}

// MARK: - Browser pages

private struct GeneralPage: View {
    @ObservedObject private var store = SettingsStore.shared
    @ObservedObject private var updater = Updater.shared
    var body: some View {
        Card(title: "Updates", footer: updater.status.isEmpty ? nil : updater.status) {
            Row(label: "Pebble \(Updater.currentVersion)") {
                if updater.busy { ProgressView().controlSize(.small) }
                Button("Check Now") { updater.check(userInitiated: true) }.disabled(updater.busy)
            }
            SwitchRow(label: "Check for updates automatically", detail: "Once a day. Pebble asks before installing.",
                      isOn: $store.settings.autoUpdate)
        }
        Card {
            Row(label: "Home page") {
                TextField("", text: $store.settings.homePage, prompt: Text("https://www.google.com"))
                    .textFieldStyle(.roundedBorder).frame(width: 260)
            }
            SwitchRow(label: "Reopen your tabs when Pebble starts", isOn: $store.settings.restoreSession)
            SwitchRow(label: "Show shortcuts on the New Tab page", isOn: $store.settings.showShortcuts)
            DefaultBrowserRow()
            Row(label: "Default page zoom") {
                Picker("", selection: $store.settings.defaultZoom) {
                    ForEach([0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
        Card(title: "Search", footer: "Suggestions send what you type in the address bar to your search engine, like Chrome and Firefox do.") {
            Row(label: "Search engine") {
                Picker("", selection: $store.settings.searchEngine) {
                    Text("Google").tag(Settings.SearchEngine.google)
                    Text("DuckDuckGo").tag(Settings.SearchEngine.duckduckgo)
                    Text("Bing").tag(Settings.SearchEngine.bing)
                    Text("Brave Search").tag(Settings.SearchEngine.brave)
                    Text("Custom").tag(Settings.SearchEngine.custom)
                }
                .labelsHidden().fixedSize()
            }
            if store.settings.searchEngine == .custom {
                Row(label: "Search URL", detail: "%s is replaced by your search.") {
                    TextField("", text: $store.settings.customSearchURL).textFieldStyle(.roundedBorder).frame(width: 260)
                }
            }
            SwitchRow(label: "Show search suggestions while typing", isOn: $store.settings.searchSuggestions)
            Row(label: "Keywords", detail: Settings.keywords.map { "\($0.key) → \($0.name)" }.joined(separator: ", ")
                + ". Type a keyword, a space, then your search.") { EmptyView() }
        }
    }
}

private struct BookmarksPage: View {
    @ObservedObject private var bookmarks = Bookmarks.shared
    var body: some View {
        if bookmarks.items.isEmpty {
            Card { Text("No bookmarks yet. Press ⌘D or click the star in the address bar to add one.").foregroundStyle(.secondary) }
        } else {
            Card(footer: "Click a name to rename it. Use the arrows to reorder.") {
                ForEach(bookmarks.items.indices, id: \.self) { i in
                    HStack(spacing: 10) {
                        Image(nsImage: Icons.fit(URL(string: bookmarks.items[i].url).flatMap(Favicons.cached(for:)))
                              ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)!)
                        VStack(alignment: .leading, spacing: 1) {
                            TextField("Name", text: $bookmarks.items[i].title).textFieldStyle(.plain)
                            Text(bookmarks.items[i].url).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Button { bookmarks.items.swapAt(i, i - 1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless).disabled(i == 0)
                        Button { bookmarks.items.swapAt(i, i + 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless).disabled(i == bookmarks.items.count - 1)
                        Button { bookmarks.items.remove(at: i) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }
}

private struct PerformancePage: View {
    @ObservedObject private var store = SettingsStore.shared
    var body: some View {
        Card(footer: "Unloaded tabs show grey titles. They use no memory and reload when you click them, keeping their history and scroll position. Tabs playing sound are never unloaded.") {
            Row(label: "Unload background tabs after") {
                Stepper("\(Int(store.settings.unloadAfterMinutes)) min", value: $store.settings.unloadAfterMinutes, in: 1...120, step: 1)
                    .fixedSize()
            }
            Row(label: "Most tabs kept loaded") {
                Stepper("\(store.settings.maxLiveTabs)", value: $store.settings.maxLiveTabs, in: 1...30).fixedSize()
            }
            SwitchRow(label: "Stop videos and sound from playing on their own", isOn: $store.settings.blockAutoplay)
        }
    }
}

private struct PrivacyPage: View {
    @State private var message = ""
    var body: some View {
        Card(footer: message.isEmpty ? nil : message) {
            SwitchRow(label: "HTTPS-only mode", detail: "Opens sites securely, and asks before using an insecure connection.",
                      isOn: Binding(get: { SettingsStore.shared.settings.httpsOnly },
                                    set: { SettingsStore.shared.settings.httpsOnly = $0 }))
            SwitchRow(label: "Clear browsing data when Pebble quits", detail: "History, cookies and site data. Your tabs still reopen.",
                      isOn: Binding(get: { SettingsStore.shared.settings.clearOnQuit },
                                    set: { SettingsStore.shared.settings.clearOnQuit = $0 }))
            Row(label: "History", detail: "Pages you've visited, used for suggestions and shortcuts.") {
                Button("Clear History") { History.shared.clear(); message = "History cleared." }
            }
            Row(label: "Cookies and website data", detail: "You'll be signed out of most websites.") {
                Button("Clear…") {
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
        }
    }
}

/// Installed extensions with on/off switches, and a small catalog to install from.
private struct ExtensionsPage: View {
    @ObservedObject private var host = ExtensionHost.shared

    var body: some View {
        Card(title: "Installed", footer: host.message.isEmpty
             ? "Switched-off extensions don't load and use no memory. The toolbar's puzzle piece shows only while one is on."
             : host.message) {
            if host.installed.isEmpty { Text("No extensions installed yet.").foregroundStyle(.secondary) }
            ForEach(host.installed) { item in
                HStack(spacing: 10) {
                    Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).lineLimit(1)
                        if !item.version.isEmpty { Text("Version \(item.version)").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 8)
                    Button("Remove") { host.remove(item.id) }.buttonStyle(.borderless)
                    Toggle("", isOn: Binding(get: { item.enabled }, set: { host.setEnabled(item.id, $0) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
        }
        Card(title: "Get extensions", footer: "Downloads the Safari build from the extension's official GitHub releases. Installed extensions get every permission they ask for.") {
            ForEach(ExtensionHost.catalog) { item in
                let isInstalled = host.installed.contains { $0.id == item.id }
                HStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled").foregroundStyle(.red).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name)
                        Text(item.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if host.busy.contains(item.id) { ProgressView().controlSize(.small) }
                    else { Button(isInstalled ? "Update" : "Install") { host.install(item) } }
                }
            }
            Row(label: "Install from a folder", detail: "An unpacked Safari web extension with a manifest.json.") {
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url { host.installFolder(url) }
                }
            }
        }
    }
}

private struct AdvancedPage: View {
    @State private var css = (try? String(contentsOf: Settings.dir.appendingPathComponent("user.css"), encoding: .utf8)) ?? ""
    @State private var saved = true

    var body: some View {
        Card(title: "Custom CSS for every page") {
            TextEditor(text: $css)
                .font(.system(.body, design: .monospaced))
                .frame(height: 120)
                .onChange(of: css) { saved = false }
            HStack {
                Button("Apply") {
                    try? css.write(to: Settings.dir.appendingPathComponent("user.css"), atomically: true, encoding: .utf8)
                    NotificationCenter.default.post(name: .settingsChanged, object: "customizations")
                    saved = true
                }
                .disabled(saved)
                Spacer()
                Button("Open Pebble Folder") { NSWorkspace.shared.open(Settings.dir) }
            }
        }
    }
}

private struct BackupPage: View {
    @ObservedObject private var store = SettingsStore.shared
    @State private var message = ""

    var body: some View {
        Card(footer: message.isEmpty ? "Saves every setting above to a file you can load on another Mac." : message) {
            Row(label: "Export settings") { Button("Export…", action: export) }
            Row(label: "Import settings") { Button("Import…", action: importFile) }
            Row(label: "Reset everything to the defaults") { Button("Reset…", action: reset) }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pebble-browser-settings.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url, let data = store.settings.encoded() else { return }
        do { try data.write(to: url); message = "Saved to \(url.lastPathComponent)." }
        catch { message = "Couldn't save: \(error.localizedDescription)" }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let data = try? Data(contentsOf: url), let settings = Settings.decode(data) {
            store.settings = settings
            message = "Loaded \(url.lastPathComponent)."
        } else {
            message = "That file isn't a Pebble Browser settings file."
        }
    }

    private func reset() {
        let alert = NSAlert()
        alert.messageText = "Reset all settings?"
        alert.informativeText = "Looks, search and performance settings go back to the defaults. Bookmarks and history are kept."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        store.settings = Settings()
        message = "Settings reset."
    }
}

// MARK: - Toolbar popover

/// The palette button's popover: mode, theme and accent, like Pebble's toolbar popup.
@MainActor
final class QuickLookController: NSHostingController<QuickLookView> {
    init(openSettings: @escaping () -> Void) {
        super.init(rootView: QuickLookView(openSettings: openSettings))
        sizingOptions = [.preferredContentSize]
    }
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not used") }
}

struct QuickLookView: View {
    let openSettings: () -> Void
    @ObservedObject private var store = SettingsStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Appearance").font(.headline)
            ModePicker()
            Divider()
            Text("Theme").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(56), spacing: 8), count: 5), alignment: .leading, spacing: 10) {
                ForEach(Settings.themes, id: \.key) { theme in
                    let dark = previewColors(store.settings) == store.settings.palette(dark: true)
                    let colors = dark ? theme.dark : theme.light
                    Button { store.settings.colorTheme = theme.key } label: {
                        VStack(spacing: 4) {
                            MiniWindow(colors: colors).frame(width: 52, height: 34)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12)))
                                .padding(2)
                                .overlay(RoundedRectangle(cornerRadius: 7)
                                    .stroke(store.settings.colorTheme == theme.key ? Color.accentColor : .clear, lineWidth: 2))
                            Text(theme.name).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            Text("Accent").font(.headline)
            AccentPicker()
            Divider()
            Button("Pebble Settings…", action: openSettings)
        }
        .padding(18)
        .frame(width: 360)
    }
}

/// Shows whether Pebble opens links from other apps, with a button to make it so.
private struct DefaultBrowserRow: View {
    @State private var isDefault = DefaultBrowserRow.check()

    var body: some View {
        Row(label: "Default browser", detail: isDefault ? "Pebble opens links from other apps." : "Links from other apps open somewhere else.") {
            Button("Make Default") {
                let app = Bundle.main.bundleURL
                NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") { _ in
                    NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "https") { _ in
                        DispatchQueue.main.async { isDefault = DefaultBrowserRow.check() }
                    }
                }
            }
            .disabled(isDefault)
        }
        .onAppear { isDefault = DefaultBrowserRow.check() }
    }

    static func check() -> Bool {
        NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)?.standardizedFileURL
            == Bundle.main.bundleURL.standardizedFileURL
    }
}
