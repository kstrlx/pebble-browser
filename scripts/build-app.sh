#!/bin/bash
# Builds "build/Pebble Browser.app". Pass --install to also copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
APP="build/Pebble Browser.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/PebbleBrowser "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$APP/Contents/MacOS/PebbleBrowser" --write-iconset "$ICONSET"
iconutil -c icns -o "$APP/Contents/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$(dirname "$ICONSET")"
codesign --force --sign - "$APP"
echo "Built $APP"
if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Pebble Browser.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Pebble Browser.app"
fi
