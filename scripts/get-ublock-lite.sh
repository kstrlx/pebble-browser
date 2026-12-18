#!/bin/bash
# Downloads the latest uBlock Origin Lite (Safari build) into Pebble Browser's Extensions folder.
# Run it again any time to update. Restart Pebble Browser afterwards.
set -euo pipefail
DEST="$HOME/Library/Application Support/PebbleBrowser/Extensions/ublock-origin-lite"
URL="$(curl -fsSL https://api.github.com/repos/uBlockOrigin/uBOL-home/releases/latest \
  | grep -oE '"browser_download_url": *"[^"]+\.safari\.zip"' | sed -E 's/.*"(https[^"]+)"/\1/')"
[ -n "$URL" ] || { echo "Could not find the Safari build in the latest release." >&2; exit 1; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
echo "Downloading $URL"
curl -fsSL "$URL" -o "$tmp/ubol.zip"
mkdir "$tmp/x"; unzip -q "$tmp/ubol.zip" -d "$tmp/x"
[ -f "$tmp/x/manifest.json" ] || { echo "Download has no manifest.json." >&2; exit 1; }
rm -rf "$DEST"; mkdir -p "$(dirname "$DEST")"; mv "$tmp/x" "$DEST"
echo "Installed uBlock Origin Lite to $DEST"
