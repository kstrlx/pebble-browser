# Pebble Browser

A small macOS browser (AppKit + WebKit) built to use little memory.

## Build

    ./scripts/build-app.sh             # makes build/Pebble Browser.app
    ./scripts/build-app.sh --install   # also copies it to /Applications
    ./scripts/test.sh                  # runs the tests in a throwaway home folder

Needs macOS 26 or later and Xcode.

## How it keeps memory low

- Tabs restored from the last session load only when you click them.
- New tabs are a native view, with no page process until you go somewhere.
- Background tabs idle for `unloadAfterMinutes` are unloaded. They keep their history and scroll position.
- At most `maxLiveTabs` tabs stay loaded across all windows. The least recently used ones are unloaded first.
- When macOS reports memory pressure, every background tab is unloaded.
- Tabs playing audio or video are never unloaded.
- Autoplay is blocked by default.
- Settings → Performance shows how many tabs are awake and can put the rest to sleep. Right-click a tab to sleep just that one.

Grey tab titles are unloaded tabs.

## Updates

Pebble checks GitHub Releases once a day (and from Pebble Browser → Check for Updates…).
When a newer version exists it asks, then downloads it, swaps it in (the old app goes to the
Trash) and restarts with your tabs. Turn this off in Settings → General.

To publish a version, commit your changes, then:

    ./scripts/release.sh 1.2.0 "What changed"

## Customizing

Open Settings with Cmd-, (or ☰ → Settings). ☰ → Appearance goes straight to the looks.
Changes apply at once. The look options match the
Pebble Firefox add-on:

- **Appearance:** Light, Dark or Auto; accent colour (or the theme's own); themes Pebble,
  Graphite, Sand, Sage, Ocean, Rose, Lavender, Midnight, or Custom with your own light and dark colours
- **Tabs:** Pill, Underline, Connected or Segmented; vertical tabs in a resizable sidebar (Shift-Cmd-E); close buttons only on hover, centred titles,
  stretch tabs to fill the bar, site icons
- **Toolbar:** Standard, Tabs below, One row or Auto-hide layout; centred address, hide back and
  forward when there's nowhere to go, home button, bookmarks bar
- **Window:** corners (Square to Large), spacing (Compact, Normal, Roomy)
- **General:** home page (blank for the New Tab page), search engine (Google, DuckDuckGo, Bing, Brave, or a custom URL), search suggestions, reopen tabs on start, default zoom
- **Bookmarks:** rename, reorder, delete
- **Performance:** when background tabs unload, how many stay loaded, autoplay
- **Privacy:** clear history, clear cookies and website data
- **Extensions:** switch installed extensions on or off, remove them, install uBlock Origin Lite
  from the catalog, or install an unpacked Safari extension from a folder
- **Advanced:** custom CSS for every page
- **Backup:** export settings to a file, import them, or reset to the defaults

Files in `~/Library/Application Support/PebbleBrowser/`:

| File | What it holds |
|---|---|
| `settings.json` | Everything in the Settings window |
| `shortcuts.json` | New Tab shortcuts you added or removed |
| `Extensions/<id>/` | Installed extensions (unpacked) |
| `bookmarks.json`, `history.sqlite` | Bookmarks and history |
| `user.css` | Custom CSS (also editable in Settings, Advanced) |
| `UserScripts/*.js` | Tampermonkey-style userscripts (`@match`, `@include`, `@exclude`, `@run-at`, `GM_addStyle`, `GM_getValue`/`GM_setValue`). No `GM_xmlhttpRequest`. Reload with Cmd-Option-R. |

Only enabled extensions load. The puzzle-piece button appears only while at least one is on.
Extensions get every permission they ask for, so only install ones you trust.

## Features

Tabs with site icons (drag to reorder, right-click for more, middle-click to close), address bar suggestions from history and your search engine, bookmarks bar and star (Cmd-D), History and Bookmarks menus, reopen closed tab (Cmd-Shift-T), find in page (Cmd-F, Cmd-G), loading bar, New Tab page with a search box and shortcuts you can add and remove (⋯ menu), multiple windows (Cmd-N), inline address completion, link preview on hover, speaker icon and mute on tabs playing sound, error pages for offline and unreachable sites, downloads button and panel with Dock badge, bookmark star popover to rename or remove, tabs keep their width while you close them, swipe back/forward and pinch zoom, pinned tabs, private windows (Shift-Cmd-N), tab search (Shift-Cmd-A), switch-to-tab suggestions, address-bar keywords (yt, wiki, gh, reddit, maps, img), per-site zoom, Paste and Go, Copy Clean Link (strips tracking parameters), HTTPS-only mode, clear data on quit, print and save page, keyboard shortcuts sheet (Cmd-/).
