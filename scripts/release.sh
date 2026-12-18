#!/bin/bash
# Publishes a new Pebble Browser version that installed copies will offer to update to.
#   ./scripts/release.sh 1.2.0 "What changed"
# Bumps the version, builds, commits, tags vX.Y.Z, pushes, and creates a GitHub release
# with Pebble-Browser.zip attached. Needs a clean working tree and the gh CLI logged in.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: release.sh X.Y.Z [notes]}"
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
