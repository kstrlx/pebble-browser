import AppKit

/// Menu bar and keyboard shortcuts. Browser actions go to the first responder,
/// which reaches the Browser window controller.
@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        main.addItem(submenu("Pebble Browser", [
            item("About Pebble Browser", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(Browser.showSettings(_:)), ","),
            item("Check for Updates…", #selector(Browser.checkForUpdates(_:))),
            .separator(),
            item("Hide Pebble Browser", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("Quit Pebble Browser", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        main.addItem(submenu("File", [
            item("New Window", #selector(Browser.newWindow(_:)), "n"),
            item("New Private Window", #selector(Browser.newPrivateWindow(_:)), "n", [.command, .shift]),
            item("New Tab", #selector(Browser.newTab(_:)), "t"),
            item("Reopen Closed Tab", #selector(Browser.reopenClosedTab(_:)), "t", [.command, .shift]),
            item("Duplicate Tab", #selector(Browser.duplicateTab(_:))),
            item("Open Location…", #selector(Browser.focusAddress(_:)), "l"),
            item("Search Tabs…", #selector(Browser.searchTabs(_:)), "a", [.command, .shift]),
            .separator(),
            item("Save Page As…", #selector(Browser.savePage(_:)), "s"),
            item("Print…", #selector(Browser.printPage(_:)), "p"),
            .separator(),
            item("Close Tab", #selector(Browser.closeTab(_:)), "w"),
        ]))

        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Copy Clean Link", #selector(Browser.copyCleanLink(_:)), "c", [.command, .shift]),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find in Page…", #selector(Browser.findInPage(_:)), "f"),
            item("Find Next", #selector(Browser.findNext(_:)), "g"),
            item("Find Previous", #selector(Browser.findPrevious(_:)), "g", [.command, .shift]),
        ]))

        main.addItem(submenu("View", [
            item("Reload Page", #selector(Browser.reloadPage(_:)), "r"),
            item("Reload Without Cache", #selector(Browser.reloadIgnoringCache(_:)), "r", [.command, .shift]),
            item("Reload Custom CSS and Scripts", #selector(Browser.reloadCustomizationsAction(_:)), "r", [.command, .option]),
            .separator(),
            item("Show or Hide Bookmarks Bar", #selector(Browser.toggleBookmarksBar(_:)), "b", [.command, .shift]),
            item("Switch Between Top and Vertical Tabs", #selector(Browser.toggleVerticalTabs(_:)), "e", [.command, .shift]),
            .separator(),
            item("Zoom In", #selector(Browser.zoomIn(_:)), "+"),
            item("Zoom In", #selector(Browser.zoomIn(_:)), "="),
            item("Zoom Out", #selector(Browser.zoomOut(_:)), "-"),
            item("Actual Size", #selector(Browser.zoomReset(_:)), "0"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        let history = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        history.submenu = historyMenu()
        main.addItem(history)

        let bookmarks = NSMenuItem(title: "Bookmarks", action: nil, keyEquivalent: "")
        let bookmarksMenu = NSMenu(title: "Bookmarks")
        bookmarksMenu.delegate = BookmarksMenuFiller.shared
        bookmarks.submenu = bookmarksMenu
        main.addItem(bookmarks)

        let arrowRight = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        let arrowLeft = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        var tabItems: [NSMenuItem] = [
            item("Show Next Tab", #selector(Browser.nextTab(_:)), "]", [.command, .shift]),
            item("Show Previous Tab", #selector(Browser.previousTab(_:)), "[", [.command, .shift]),
            item("Next Tab", #selector(Browser.nextTab(_:)), arrowRight, [.command, .option]),
            item("Previous Tab", #selector(Browser.previousTab(_:)), arrowLeft, [.command, .option]),
            .separator(),
        ]
        for n in 1...9 {
            let tabItem = item(n == 9 ? "Last Tab" : "Tab \(n)", #selector(Browser.selectTabNumber(_:)), "\(n)")
            tabItem.tag = n
            tabItems.append(tabItem)
        }
        main.addItem(submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            .separator(),
        ] + tabItems))
        main.addItem(submenu("Help", [
            item("Keyboard Shortcuts", #selector(AppDelegate.showShortcuts(_:)), "/"),
        ]))

        return main
    }

    /// History menu: back/forward plus recently visited pages, filled each time it opens.
    static func historyMenu() -> NSMenu {
        let menu = NSMenu(title: "History")
        menu.delegate = HistoryMenuFiller.shared
        HistoryMenuFiller.shared.menuNeedsUpdate(menu)
        return menu
    }

    fileprivate static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }

    fileprivate static func item(_ title: String, _ action: Selector, _ key: String = "",
                                 _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    fileprivate static func pageItem(title: String, url: URL) -> NSMenuItem {
        let entry = NSMenuItem(title: String(title.prefix(70)), action: #selector(Browser.openURLFromMenu(_:)), keyEquivalent: "")
        entry.representedObject = url
        entry.image = Icons.fit(Favicons.cached(for: url)) ?? Icons.symbol("globe")
        entry.toolTip = url.absoluteString
        return entry
    }
}

@MainActor
private final class HistoryMenuFiller: NSObject, NSMenuDelegate {
    static let shared = HistoryMenuFiller()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(MainMenu.item("Back", #selector(Browser.goBack(_:)), "["))
        menu.addItem(MainMenu.item("Forward", #selector(Browser.goForward(_:)), "]"))
        menu.addItem(MainMenu.item("Reopen Closed Tab", #selector(Browser.reopenClosedTab(_:)), "t", [.command, .shift]))
        menu.addItem(MainMenu.item("Show All History", #selector(Browser.showHistory(_:)), "y"))
        menu.addItem(.separator())
        let header = NSMenuItem(title: "Recently Visited", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for entry in History.shared.recent(limit: 20) {
            guard let url = URL(string: entry.url) else { continue }
            menu.addItem(MainMenu.pageItem(title: entry.title.isEmpty ? entry.url : entry.title, url: url))
        }
    }
}

@MainActor
private final class BookmarksMenuFiller: NSObject, NSMenuDelegate {
    static let shared = BookmarksMenuFiller()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(MainMenu.item("Bookmark This Page", #selector(Browser.bookmarkPage(_:)), "d"))
        menu.addItem(MainMenu.item("Show or Hide Bookmarks Bar", #selector(Browser.toggleBookmarksBar(_:)), "b", [.command, .shift]))
        menu.addItem(MainMenu.item("Edit Bookmarks…", #selector(Browser.showBookmarksSettings(_:))))
        menu.addItem(.separator())
        for bookmark in Bookmarks.shared.items {
            guard let url = URL(string: bookmark.url) else { continue }
            menu.addItem(MainMenu.pageItem(title: bookmark.title, url: url))
        }
    }
}
