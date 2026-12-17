#!/usr/bin/env bash
# scripts/package-dmg.sh — Package build/release/Loft.app into build/release/Loft.dmg.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RELEASE_DIR="$PROJECT_DIR/build/release"
APP_BUNDLE="$RELEASE_DIR/Loft.app"
DMG_PATH="$RELEASE_DIR/Loft.dmg"
STAGE_DIR="$(mktemp -d /tmp/loft-dmg.XXXXXX)"

cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

if [[ ! -d "$APP_BUNDLE" ]]; then
    bash "$SCRIPT_DIR/build.sh" "$@"
fi

cp -R "$APP_BUNDLE" "$STAGE_DIR/Loft.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$DMG_PATH"
hdiutil create \
    -volname "Loft" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "Packaged $DMG_PATH"
