import AppKit
import WebKit
import XCTest
@testable import PebbleBrowser

/// Run with scripts/test.sh, which points the app's data folder at a throwaway home.
@MainActor
final class BrowserTests: XCTestCase {
    override func setUp() async throws {
        let home = ProcessInfo.processInfo.environment["PEBBLE_TEST_HOME"] ?? ""
        try XCTSkipIf(home.isEmpty, "Run scripts/test.sh")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
        guard support.contains(URL(fileURLWithPath: home).lastPathComponent) else { return XCTFail("Not isolated: \(support)"); }
        _ = NSApplication.shared
        change { $0 = Settings(); $0.homePage = ""; $0.autoUpdate = false }
    }

    override func tearDown() async throws {
        for browser in Browser.all { browser.window?.close() }
    }

    // MARK: Helpers

    private func change(_ edit: (inout Settings) -> Void) {
        var s = SettingsStore.shared.settings
        edit(&s)
        SettingsStore.shared.settings = s
    }

    private func makeBrowser(tabs: Int, width: CGFloat = 1240) -> Browser {
        let browser = Browser()
        browser.window?.setFrame(NSRect(x: 40, y: 40, width: width, height: 720), display: false)
        for _ in 0..<tabs { browser.openTab(url: nil) }
        settle(browser)
        return browser
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { find(type, in: $0) }
    }
    private func strip(_ b: Browser) -> TabStripView { find(TabStripView.self, in: b.window!.contentView!)[0] }
    private func tabsOnScreen(_ b: Browser) -> [TabView] {
        find(TabView.self, in: strip(b)).sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
    }
    private func settle(_ b: Browser) {
        b.window?.contentView?.layoutSubtreeIfNeeded()
        strip(b).advanceSlide(to: 1)
        b.window?.contentView?.layoutSubtreeIfNeeded()
    }
    private func dividersShown(_ b: Browser) -> Int {
        let clip = strip(b).subviews.first { $0 is TabClipView }!
        return clip.subviews.filter { $0 is ColorView && !$0.isHidden && $0.alphaValue > 0.5 && min($0.frame.width, $0.frame.height) == 1 }.count
    }
    private func wait(_ seconds: Double = 8, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
    }
    private func snapshot(_ b: Browser, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PEBBLE_SNAPSHOTS"], let view = b.window?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    // MARK: Sliding

    func testNewTabSlidesOpen() {
        let b = makeBrowser(tabs: 3)
        let s = strip(b)
        b.openTab(url: nil)
        b.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(s.isSliding)
        let new = s.tabViews[3]
        XCTAssertEqual(new.frame.width, 0)
        var last: CGFloat = 0
        for t in stride(from: 0.1, to: 1, by: 0.1) {
            s.advanceSlide(to: t)
            XCTAssertGreaterThan(new.frame.width, last)
            last = new.frame.width
        }
        s.advanceSlide(to: 1)
        XCTAssertEqual(new.frame.width, 240)
        XCTAssertFalse(s.isSliding)
    }

    func testClosedTabSlidesShutWithoutOverlap() {
        let b = makeBrowser(tabs: 4)
        let s = strip(b)
        b.close(b.tabs[1])
        b.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(tabsOnScreen(b).count, 4, "the closing tab stays while it slides")
        var lastX = s.tabViews[1].frame.minX
        for t in stride(from: 0.1, to: 1, by: 0.1) {
            s.advanceSlide(to: t)
            let row = tabsOnScreen(b)
            for (a, c) in zip(row, row.dropFirst()) { XCTAssertLessThanOrEqual(a.frame.maxX, c.frame.minX) }
            XCTAssertLessThan(s.tabViews[1].frame.minX, lastX)
            lastX = s.tabViews[1].frame.minX
        }
        s.advanceSlide(to: 1)
        XCTAssertEqual(tabsOnScreen(b).count, 3)
        XCTAssertEqual(s.tabViews.map(\.frame.minX), [0, 244, 488])
    }

    func testSlideRunsByItselfOnScreen() async {
        let b = makeBrowser(tabs: 3)
        b.window?.orderFrontRegardless()
        b.openTab(url: nil)
        let new = strip(b).tabViews[3]
        var widths = Set<CGFloat>()
        let start = Date()
        while strip(b).isSliding, Date().timeIntervalSince(start) < 3 {
            widths.insert(new.frame.width)
            try? await Task.sleep(nanoseconds: 4_000_000)
        }
        print("slide: \(widths.count) widths in \(Date().timeIntervalSince(start)) s")
        XCTAssertFalse(strip(b).isSliding)
        XCTAssertGreaterThan(widths.count, 5)
        b.close(b.tabs[0])
        await wait(3) { !self.strip(b).isSliding }
        XCTAssertEqual(tabsOnScreen(b).count, 3)
    }

    func testRapidOpenAndCloseEndsClean() {
        let b = makeBrowser(tabs: 5)
        let s = strip(b)
        for i in 0..<12 {
            if i % 3 == 0 { b.close(b.tabs[i % b.tabs.count]) } else { b.openTab(url: nil, after: b.tabs.first) }
            s.advanceSlide(to: 0.3)
        }
        settle(b)
        XCTAssertEqual(tabsOnScreen(b).count, b.tabs.count)
        let row = tabsOnScreen(b)
        for (a, c) in zip(row, row.dropFirst()) { XCTAssertEqual(c.frame.minX - a.frame.maxX, 4) }
    }

    // MARK: Sizes

    func testTabSizes() {
        let b = makeBrowser(tabs: 2)
        let s = strip(b)
        XCTAssertEqual(s.tabViews.map(\.frame.width), [240, 240])
        let plus = s.newTabButton.frame
        for _ in 0..<6 { b.openTab(url: nil) }
        settle(b)
        XCTAssertLessThan(s.tabViews[0].frame.width, 240)
        XCTAssertGreaterThan(s.tabViews[0].frame.width, 88)
        XCTAssertEqual(s.newTabButton.frame, plus)
        for _ in 0..<20 { b.openTab(url: nil) }
        settle(b)
        XCTAssertEqual(s.tabViews[0].frame.width, 88)
    }

    func testStretchFillsBar() {
        XCTAssertFalse(Settings().fillTabs)
        let b = makeBrowser(tabs: 2)
        change { $0.fillTabs = true }
        settle(b)
        XCTAssertGreaterThan(strip(b).tabViews[0].frame.width, 500)
    }

    func testDividers() {
        let b = makeBrowser(tabs: 2)
        XCTAssertEqual(dividersShown(b), 1)
        b.openTab(url: nil)
        settle(b)
        XCTAssertEqual(dividersShown(b), 2)
        for style in Settings.TabStyle.allCases {
            change { $0.tabStyle = style }
            settle(b)
            XCTAssertGreaterThanOrEqual(dividersShown(b), 1, "\(style)")
        }
    }

    // MARK: Vertical tabs

    func testVerticalTabs() {
        XCTAssertFalse(Settings().verticalTabs)
        let b = makeBrowser(tabs: 3)
        change { $0.verticalTabs = true }
        settle(b)
        let s = strip(b)
        XCTAssertTrue(s.superview is SidebarView)
        XCTAssertEqual(Set(s.tabViews.map(\.frame.minX)), [0])
        XCTAssertEqual(s.tabViews.map(\.frame.minY), [0, 38, 76])
        XCTAssertEqual(dividersShown(b), 2)
        let card = find(CardView.self, in: b.window!.contentView!)[0]
        XCTAssertEqual(card.frame.minX, 220)
        b.close(b.tabs[0])
        s.advanceSlide(to: 0.5)
        XCTAssertEqual(tabsOnScreen(b).count, 3)
        settle(b)
        XCTAssertEqual(tabsOnScreen(b).count, 2)
        for layout in Settings.Layout.allCases { change { $0.layout = layout }; settle(b) }
        change { $0.verticalTabs = false; $0.layout = .standard }
        settle(b)
        XCTAssertTrue(strip(b).superview is ChromeView)
        XCTAssertEqual(card.frame.minX, 0)
    }

    // MARK: Settings, memory and session

    func testHomeButtonWithBlankHomePage() async {
        let b = makeBrowser(tabs: 0)
        b.openTab(url: URL(string: "data:text/html,hi")!)
        b.goHome(nil)
        XCTAssertEqual(b.tabs.count, 2)
        XCTAssertTrue(b.activeTab!.isBlank)
        b.goHome(nil)
        XCTAssertEqual(b.tabs.count, 2)
    }

    func testDefaultZoomAppliesToOpenPages() {
        let b = makeBrowser(tabs: 0)
        b.openTab(url: URL(string: "data:text/html,hi")!)
        change { $0.defaultZoom = 1.25 }
        XCTAssertEqual(b.activeTab!.webView!.pageZoom, 1.25, accuracy: 0.001)
    }

    func testShortcutsSwitchUpdatesOpenNewTabPage() {
        let b = makeBrowser(tabs: 1)
        let page = find(NewTabView.self, in: b.window!.contentView!)[0]
        let shown = { page.subviews.filter { !$0.isHidden }.count }
        let before = shown()
        change { $0.showShortcuts = false }
        XCTAssertEqual(shown(), 1)
        change { $0.showShortcuts = true }
        XCTAssertEqual(shown(), before)
        XCTAssertGreaterThan(before, 1)
    }

    func testLoadedTabLimitCoversEveryWindow() async {
        change { $0.maxLiveTabs = 3 }
        let page = URL(string: "data:text/html,hi")!
        let a = makeBrowser(tabs: 0), b = makeBrowser(tabs: 0)
        for browser in [a, b] { for _ in 0..<4 { browser.openTab(url: page) } }
        await wait { MemoryManager.shared.loadedCount <= 3 }
        XCTAssertEqual(MemoryManager.shared.loadedCount, 3)
        XCTAssertTrue(a.activeTab!.isLoaded && b.activeTab!.isLoaded)
        MemoryManager.shared.sleepBackgroundTabs()
        await wait { MemoryManager.shared.loadedCount == 2 }
        XCTAssertEqual(MemoryManager.shared.loadedCount, 2)
    }

    func testClosingLastWindowKeepsTabsForNextTime() {
        let b = makeBrowser(tabs: 3)
        b.window?.close()
        XCTAssertTrue(Browser.all.isEmpty)
        Browser.saveAll()   // quitting saves again
        XCTAssertEqual(Browser.savedSessions().first?.tabs.count, 3)
        Browser.openSavedWindows()
        XCTAssertEqual(Browser.all.first?.tabs.count, 3)
    }

    // MARK: Pictures (only when PEBBLE_SNAPSHOTS is set)

    func testSettingsSnapshots() async throws {
        let dir = ProcessInfo.processInfo.environment["PEBBLE_SNAPSHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "Set PEBBLE_SNAPSHOTS to a folder")
        change { $0.mode = .light; $0.verticalTabs = true }
        for page in [SettingsPage.tabs, .performance, .toolbar, .general] {
            SettingsWindow.show(page)
            try await Task.sleep(nanoseconds: 700_000_000)
            let view = SettingsWindow.shared!.window!.contentView!.superview!
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings-\(page).png"))
        }
        SettingsWindow.shared?.window?.close()
    }

    func testSnapshots() {
        let b = makeBrowser(tabs: 0, width: 1100)
        for title in ["Apple", "Wikipedia, the free encyclopedia", "GitHub", "YouTube"] {
            let tab = b.openTab(url: nil)
            tab.setTitleForTesting(title)
        }
        b.select(b.tabs[1])
        for dark in [false, true] {
            for vertical in [false, true] {
                for style in Settings.TabStyle.allCases {
                    change { $0.mode = dark ? .dark : .light; $0.verticalTabs = vertical; $0.tabStyle = style }
                    settle(b)
                    snapshot(b, "\(dark ? "dark" : "light")-\(vertical ? "side" : "top")-\(style)")
                }
            }
        }
        change { $0.tabStyle = .pill; $0.verticalTabs = false; $0.showFavicons = false }
        settle(b)
        snapshot(b, "no-icons")
        change { $0.showFavicons = true }
        settle(b)
        b.openTab(url: nil)
        strip(b).advanceSlide(to: 0.2)
        snapshot(b, "slide-open")
    }
}
