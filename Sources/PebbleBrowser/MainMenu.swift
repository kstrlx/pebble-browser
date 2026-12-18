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
            item("Open Pebble Folder…", #selector(Browser.openPebbleFolder(_:)), ","),
            item("Reload Customizations", #selector(Browser.reloadCustomizationsAction(_:)), "r", [.command, .option]),
            .separator(),
            item("Hide Pebble Browser", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("Quit Pebble Browser", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        main.addItem(submenu("File", [
            item("New Tab", #selector(Browser.newTab(_:)), "t"),
            item("Open Location…", #selector(Browser.focusAddress(_:)), "l"),
            item("Close Tab", #selector(Browser.closeTab(_:)), "w"),
        ]))

        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))

        main.addItem(submenu("View", [
            item("Reload Page", #selector(Browser.reloadPage(_:)), "r"),
            .separator(),
            item("Zoom In", #selector(Browser.zoomIn(_:)), "+"),
            item("Zoom In", #selector(Browser.zoomIn(_:)), "="),
            item("Zoom Out", #selector(Browser.zoomOut(_:)), "-"),
            item("Actual Size", #selector(Browser.zoomReset(_:)), "0"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        main.addItem(submenu("History", [
            item("Back", #selector(Browser.goBack(_:)), "["),
            item("Forward", #selector(Browser.goForward(_:)), "]"),
        ]))

        var tabItems: [NSMenuItem] = [
            item("Show Next Tab", #selector(Browser.nextTab(_:)), "]", [.command, .shift]),
            item("Show Previous Tab", #selector(Browser.previousTab(_:)), "[", [.command, .shift]),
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

        return main
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        return holder
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
