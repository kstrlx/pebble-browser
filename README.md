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

Everything lives in `~/Library/Application Support/PebbleBrowser/` (Pebble Browser menu, then Open Pebble Folder, or Cmd-,):

| File | What it does |
|---|---|
| `settings.json` | `homePage`, `searchURL` (`%s` is the query), `unloadAfterMinutes`, `maxLiveTabs`, `blockAutoplay` |
| `user.css` | CSS added to every page |
| `UserScripts/*.js` | Tampermonkey-style userscripts (`@match`, `@include`, `@exclude`, `@run-at`, `GM_addStyle`, `GM_getValue`/`GM_setValue`). No `GM_xmlhttpRequest`. |
| `Extensions/<name>/` | Unpacked web extensions (a folder with `manifest.json`), loaded with WKWebExtension |

After editing `user.css` or userscripts, use Pebble Browser menu, then Reload Customizations (Cmd-Option-R). Settings and extensions apply on restart.

Extensions get every permission they ask for, because you installed them by hand. Only add extensions you trust.
