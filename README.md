# Pebble Browser

A small macOS browser (AppKit + WebKit) built to use little memory.

## Build

    ./scripts/build-app.sh             # makes build/Pebble Browser.app
    ./scripts/build-app.sh --install   # also copies it to /Applications
    ./scripts/get-ublock-lite.sh       # installs or updates uBlock Origin Lite

Needs macOS 26 or later and Xcode.

## How it keeps memory low

- Tabs restored from the last session load only when you click them.
- New tabs are a native view, with no page process until you go somewhere.
- Background tabs idle for `unloadAfterMinutes` are unloaded. They keep their history and scroll position.
- At most `maxLiveTabs` tabs stay loaded. The least recently used ones are unloaded first.
- When macOS reports memory pressure, every background tab is unloaded.
- Tabs playing audio or video are never unloaded.
- Autoplay is blocked by default.

Grey tab titles are unloaded tabs.

## Customizing

Open Settings with Cmd-, (or ☰ → Settings). The palette button in the toolbar is a quick
popover for mode, theme and accent. Changes apply at once. The look options match the
Pebble Firefox add-on:

- **Appearance:** Light, Dark or Auto; accent colour (or the theme's own); themes Pebble,
  Graphite, Sand, Sage, Ocean, Rose, Lavender, Midnight, or Custom with your own light and dark colours
- **Tabs:** Pill, Underline, Connected or Segmented; close buttons only on hover, centred titles,
  stretch tabs to fill the bar, site icons
- **Toolbar:** Standard, Tabs below, One row or Auto-hide layout; centred address, hide back and
  forward when there's nowhere to go, home button, bookmarks bar
- **Window:** corners (Square to Large), spacing (Compact, Normal, Roomy), page as a rounded card
  or edge to edge, window buttons (macOS, GNOME or system) on the left or right
- **General:** home page, search engine (Google, DuckDuckGo, Bing, Brave, or a custom URL), search suggestions, reopen tabs on start, default zoom
- **Bookmarks:** rename, reorder, delete
- **Performance:** when background tabs unload, how many stay loaded, autoplay
- **Privacy:** clear history, clear cookies and website data
- **Extensions:** installed extensions, custom CSS for every page
- **Backup:** export settings to a file, import them, or reset to the defaults

Files in `~/Library/Application Support/PebbleBrowser/`:

| File | What it holds |
|---|---|
| `settings.json` | Everything in the Settings window |
| `bookmarks.json`, `history.sqlite` | Bookmarks and history |
| `user.css` | Custom CSS (also editable in Settings, Advanced) |
| `UserScripts/*.js` | Tampermonkey-style userscripts (`@match`, `@include`, `@exclude`, `@run-at`, `GM_addStyle`, `GM_getValue`/`GM_setValue`). No `GM_xmlhttpRequest`. Reload with Cmd-Option-R. |
| `Extensions/<name>/` | Unpacked web extensions, loaded on start |

Extensions get every permission they ask for, because you installed them by hand. Only add extensions you trust.

## Features

Tabs with site icons (drag to reorder, right-click for more, middle-click to close), address bar suggestions from history and your search engine, bookmarks bar and star (Cmd-D), History and Bookmarks menus, reopen closed tab (Cmd-Shift-T), find in page (Cmd-F, Cmd-G), loading bar, new-tab page with your most visited sites, downloads to ~/Downloads, web extension toolbar buttons with badges and right-click menus.
