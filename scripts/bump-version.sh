#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION_FILE="$PROJECT_DIR/VERSION"
SWIFT_VERSION_FILE="$PROJECT_DIR/Sources/LoftCore/LoftCoreInfo.swift"
PLIST_FILE="$PROJECT_DIR/Sources/LoftApp/Resources/Info.plist"

DRY_RUN=0
SPEC=""

for arg in "$@"; do
    case "$arg" in
        --dry-run)
            DRY_RUN=1
            ;;
        -h|--help)
            echo "Usage: bump-version.sh [patch|minor|major|X.Y.Z] [--dry-run]"
            exit 0
            ;;
        *)
            if [[ -n "$SPEC" ]]; then
                echo "ERROR: Unexpected extra argument: $arg" >&2
                exit 1
            fi
            SPEC="$arg"
            ;;
    esac
done

if [[ -z "$SPEC" ]]; then
    SPEC="patch"
fi

test -f "$VERSION_FILE" || { echo "ERROR: Missing $VERSION_FILE" >&2; exit 1; }
CURRENT="$(tr -d '[:space:]' < "$VERSION_FILE")"
if [[ ! "$CURRENT" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    echo "ERROR: Invalid current VERSION '$CURRENT' (expected X.Y.Z)" >&2
    exit 1
fi

MAJOR="${BASH_REMATCH[1]}"
MINOR="${BASH_REMATCH[2]}"
PATCH="${BASH_REMATCH[3]}"

case "$SPEC" in
    patch)
        NEXT="${MAJOR}.${MINOR}.$((PATCH + 1))"
        ;;
    minor)
        NEXT="${MAJOR}.$((MINOR + 1)).0"
        ;;
    major)
        NEXT="$((MAJOR + 1)).0.0"
        ;;
    *)
        if [[ ! "$SPEC" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            echo "ERROR: Invalid version spec '$SPEC' (use patch, minor, major, or X.Y.Z)" >&2
            exit 1
        fi
        NEXT="$SPEC"
        ;;
esac

echo "Version: ${CURRENT} -> ${NEXT}"
if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Mode: dry-run (no files modified)"
    exit 0
fi

printf '%s\n' "$NEXT" > "$VERSION_FILE"

perl -i -pe "s/public static let version = \"[0-9]+\\.[0-9]+\\.[0-9]+\"/public static let version = \"${NEXT}\"/" "$SWIFT_VERSION_FILE"
if ! grep -q "public static let version = \"${NEXT}\"" "$SWIFT_VERSION_FILE"; then
    echo "ERROR: Failed to update $SWIFT_VERSION_FILE" >&2
    exit 1
fi

perl -0777 -i -pe "s{(<key>CFBundleShortVersionString</key>\\s*<string>)[^<]*(</string>)}{\${1}${NEXT}\${2}}s; s{(<key>CFBundleVersion</key>\\s*<string>)[^<]*(</string>)}{\${1}${NEXT}\${2}}s" "$PLIST_FILE"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_FILE")" = "$NEXT"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST_FILE")" = "$NEXT"
plutil -lint "$PLIST_FILE" >/dev/null

echo "Updated:"
echo "  - VERSION"
echo "  - Sources/LoftCore/LoftCoreInfo.swift"
echo "  - Sources/LoftApp/Resources/Info.plist"
