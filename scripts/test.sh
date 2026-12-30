#!/bin/bash
# Runs the tests in a throwaway home folder, so they never touch your real tabs, settings or logins.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --build-tests
export PEBBLE_TEST_HOME="$(mktemp -d)"
trap 'rm -rf "$PEBBLE_TEST_HOME"' EXIT
CFFIXED_USER_HOME="$PEBBLE_TEST_HOME" swift test --skip-build "$@"
