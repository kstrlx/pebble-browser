#!/bin/bash
# Publishes a new Pebble Browser version that installed copies will offer to update to,
# then restarts Pebble on this Mac on the new build.
#   ./scripts/release.sh                     # next patch version (1.2.0 -> 1.2.1)
#   ./scripts/release.sh 1.3.0 "What changed"
# Bumps the version, builds, commits, tags vX.Y.Z, pushes, and creates a GitHub release
# with Pebble-Browser.zip attached. Needs a clean working tree and the gh CLI logged in.
set -euo pipefail
cd "$(dirname "$0")/.."
LAST="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//')"
LAST="${LAST:-0.0.0}"
VERSION="${1:-$(echo "$LAST" | awk -F. '{print $1"."$2"."$3+1}')}"
NOTES="${2:-Pebble Browser $VERSION}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.0" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first." >&2; exit 1; }

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" Resources/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" Resources/Info.plist
./scripts/build-app.sh
mkdir -p dist
rm -f dist/Pebble-Browser.zip
ditto -c -k --keepParent "build/Pebble Browser.app" dist/Pebble-Browser.zip

git add Resources/Info.plist
git commit -m "Pebble Browser $VERSION"
git tag -a "v$VERSION" -m "Pebble Browser $VERSION"
git push origin main "v$VERSION"
gh release create "v$VERSION" dist/Pebble-Browser.zip --title "Pebble Browser $VERSION" --notes "$NOTES"
echo "Released $VERSION"

# Restart Pebble on the new build. Quitting normally saves the open tabs, which reopen.
osascript -e 'tell application id "local.pebble.browser" to quit' 2>/dev/null || true
for _ in $(seq 1 50); do pgrep -x PebbleBrowser >/dev/null || break; sleep 0.2; done
open "build/Pebble Browser.app"
echo "Restarted Pebble $VERSION"
