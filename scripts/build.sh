#!/usr/bin/env bash
# scripts/build.sh — Assemble Loft.app bundle from SPM release binaries.
# Usage:
#   ./scripts/build.sh [--prebuilt-dir <dir>] [--sign "<identity>"] [--no-sign]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

PREBUILT_DIR=""
SIGN_IDENTITY=""
NO_SIGN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prebuilt-dir)
            PREBUILT_DIR="$2"
            shift 2
            ;;
        --sign)
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --no-sign)
            NO_SIGN=1
            shift
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

BUILD_DIR="$PROJECT_DIR/build"
RELEASE_DIR="$BUILD_DIR/release"
APP_BUNDLE="$RELEASE_DIR/Loft.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

if [[ -n "$PREBUILT_DIR" ]]; then
    BIN_DIR="$PREBUILT_DIR"
else
    swift build -c release --package-path "$PROJECT_DIR"
    BIN_DIR="$(swift build -c release --package-path "$PROJECT_DIR" --show-bin-path)"
fi

APP_BIN="$BIN_DIR/LoftApp"
CLI_BIN="$BIN_DIR/loft"

test -f "$APP_BIN" || { echo "ERROR: Missing LoftApp at $APP_BIN" >&2; exit 1; }
test -f "$CLI_BIN" || { echo "ERROR: Missing loft at $CLI_BIN" >&2; exit 1; }

cp "$APP_BIN" "$MACOS_DIR/LoftApp"
cp "$CLI_BIN" "$MACOS_DIR/loft"
chmod +x "$MACOS_DIR/LoftApp" "$MACOS_DIR/loft"

cp "$PROJECT_DIR/Sources/LoftApp/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

if [[ "$NO_SIGN" -eq 0 && -n "$SIGN_IDENTITY" ]]; then
    ENTITLEMENTS="$PROJECT_DIR/Sources/LoftApp/Resources/LoftApp.entitlements"
    TIMESTAMP_FLAG="--timestamp"
    if ! codesign --force --options runtime \
        --sign "$SIGN_IDENTITY" \
        --identifier "com.nocoo.loft.cli" \
        "$TIMESTAMP_FLAG" \
        "$MACOS_DIR/loft" 2>/dev/null; then
        TIMESTAMP_FLAG="--timestamp=none"
        codesign --force --options runtime \
            --sign "$SIGN_IDENTITY" \
            --identifier "com.nocoo.loft.cli" \
            "$TIMESTAMP_FLAG" \
            "$MACOS_DIR/loft"
    fi
    codesign --force --options runtime \
        --sign "$SIGN_IDENTITY" \
        --identifier "com.nocoo.loft" \
        --entitlements "$ENTITLEMENTS" \
        "$TIMESTAMP_FLAG" \
        "$APP_BUNDLE"
    codesign --verify --deep --strict "$APP_BUNDLE"
fi

echo "Built $APP_BUNDLE (LoftApp + loft)"
