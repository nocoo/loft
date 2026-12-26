#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

SIGN_IDENTITY="${LOFT_SIGN_IDENTITY:-}"
ARCH="arm64"
OUT_DIR="$PROJECT_DIR/build/dist"

usage() {
  cat <<'EOF'
Usage: ./scripts/package-release.sh --sign <identity> [--out-dir <dir>]

Build, strip, sign, and package Apple Silicon (arm64-only) Loft.app into a
drag-and-drop DMG, a metadata-preserving ditto zip, and SHA256SUMS.txt.
Never falls back to ad-hoc signing.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sign)
      SIGN_IDENTITY="${2:-}"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$SIGN_IDENTITY" || "$SIGN_IDENTITY" == "-" ]]; then
  echo "ERROR: pass a valid --sign <identity> or set LOFT_SIGN_IDENTITY (ad-hoc '-' is forbidden)." >&2
  exit 1
fi

ARCH_FLAGS=(--arch arm64)

VERSION_STR="$(tr -d '[:space:]' < "$PROJECT_DIR/VERSION")"
if [[ ! "$VERSION_STR" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "ERROR: Invalid VERSION '$VERSION_STR'" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d /tmp/loft-release-XXXXXX)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

cd "$PROJECT_DIR"
swift build -c release "${ARCH_FLAGS[@]}" --product LoftApp \
  -Xswiftc -Osize -Xswiftc -gnone -Xswiftc -cross-module-optimization \
  -Xcc -Oz \
  -Xlinker -dead_strip -Xlinker -exported_symbol -Xlinker _main \
  --package-path "$PROJECT_DIR"
BIN_DIR="$(swift build -c release "${ARCH_FLAGS[@]}" --package-path "$PROJECT_DIR" --show-bin-path)"

PREBUILT="$TMP_DIR/bins"
mkdir -p "$PREBUILT"
cp "$BIN_DIR/LoftApp" "$PREBUILT/LoftApp"
xcrun clang -arch arm64 -Oz -mmacosx-version-min=14.0 -Wl,-dead_strip \
  -o "$PREBUILT/loft" "$SCRIPT_DIR/loft-shim.c"
strip "$PREBUILT/LoftApp" "$PREBUILT/loft"

bash "$SCRIPT_DIR/build.sh" --prebuilt-dir "$PREBUILT" --sign "$SIGN_IDENTITY"

APP_BUNDLE="$PROJECT_DIR/build/release/Loft.app"
test "$("$APP_BUNDLE/Contents/MacOS/loft" --version | tr -d '\r\n')" = "loft $VERSION_STR"
APP_ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/LoftApp")"
CLI_ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/loft")"
if [[ "$APP_ARCHS" != "arm64" || "$CLI_ARCHS" != "arm64" ]]; then
  echo "ERROR: Expected arm64-only binaries (got LoftApp='$APP_ARCHS', loft='$CLI_ARCHS')" >&2
  exit 1
fi
codesign --verify --deep --strict "$APP_BUNDLE"

BUNDLE_BYTES="$(find "$APP_BUNDLE" -type f -exec stat -f%z {} + | awk '{sum+=$1} END {print sum+0}')"
if [[ "$BUNDLE_BYTES" -ge 10000000 ]]; then
  echo "ERROR: Loft.app exceeds 10 MB cap (${BUNDLE_BYTES} bytes)" >&2
  exit 1
fi

STAGING="$TMP_DIR/dmg"
mkdir -p "$STAGING" "$OUT_DIR"
ditto "$APP_BUNDLE" "$STAGING/Loft.app"
ln -s /Applications "$STAGING/Applications"

cat > "$STAGING/README.txt" <<EOF
Loft v${VERSION_STR} (${ARCH}, Apple Silicon, macOS 14.0+)
==================================================

中文安装说明
------------
1. 将 Loft.app 拖入 Applications（应用程序）目录。
2. 首次打开若遇到 Gatekeeper 拦截，请在终端执行：

   xattr -dr com.apple.quarantine /Applications/Loft.app && open /Applications/Loft.app

3. 内置 CLI 路径：/Applications/Loft.app/Contents/MacOS/loft（可在设置页一键安装软链接）。

English Install Notes
---------------------
1. Drag Loft.app into Applications.
2. If macOS Gatekeeper blocks launch, run:

   xattr -dr com.apple.quarantine /Applications/Loft.app && open /Applications/Loft.app

3. Bundled CLI path: /Applications/Loft.app/Contents/MacOS/loft
EOF

BASE_NAME="Loft-v${VERSION_STR}-macos-${ARCH}"
DMG_PATH="$OUT_DIR/${BASE_NAME}.dmg"
ZIP_PATH="$OUT_DIR/${BASE_NAME}.zip"
SUMS_PATH="$OUT_DIR/SHA256SUMS.txt"

rm -f "$OUT_DIR/Loft-v${VERSION_STR}-macos-"*.dmg "$OUT_DIR/Loft-v${VERSION_STR}-macos-"*.zip "$SUMS_PATH"
hdiutil create -volname "Loft ${VERSION_STR}" -srcfolder "$STAGING" -ov -format UDZO -imagekey zlib-level=9 "$DMG_PATH" >/dev/null
if ! codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH" 2>/dev/null; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$DMG_PATH"
fi
codesign --verify "$DMG_PATH"

ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
(cd "$OUT_DIR" && shasum -a 256 "${BASE_NAME}.dmg" "${BASE_NAME}.zip" > SHA256SUMS.txt)

echo "Packaged release assets in $OUT_DIR:"
echo "  - $DMG_PATH"
echo "  - $ZIP_PATH"
echo "  - $SUMS_PATH"
echo "Loft.app size: ${BUNDLE_BYTES} bytes (${APP_ARCHS})"
