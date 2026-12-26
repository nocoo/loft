#!/bin/bash
# Pre-push gate: B1 Build + L3 Integration + L4 E2E + P1 Package + G1 Secrets on target OIDs.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:${PATH:-}"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

ZERO_OID="0000000000000000000000000000000000000000"
repo="$(git rev-parse --show-toplevel)"

oids=()
seen_commits=" "
while read -r _local_ref local_oid _remote_ref _remote_oid; do
    if [ -z "${local_oid:-}" ] || [ "$local_oid" = "$ZERO_OID" ]; then
        continue
    fi
    commit_oid="$(git -C "$repo" rev-parse "${local_oid}^{commit}")"
    case "$seen_commits" in
        *" $commit_oid "*)
            echo "Pre-push: skipping duplicate commit $commit_oid (already queued in this push)."
            continue
            ;;
    esac
    seen_commits="${seen_commits}${commit_oid} "
    oids+=("$commit_oid")
done

if [ ${#oids[@]} -eq 0 ]; then
    echo "Pre-push: delete-only push, skipping."
    exit 0
fi

snapshot=""
cleanup() {
    if [ -n "${snapshot:-}" ]; then
        rm -rf "$snapshot"
        snapshot=""
    fi
}
trap cleanup EXIT

for oid in "${oids[@]}"; do
    echo "=== Pre-push: commit $oid ==="
    snapshot="$(mktemp -d /tmp/loft-push-XXXXXX)"
    git -C "$repo" archive "$oid" | tar -x -C "$snapshot"

    pushd "$snapshot" >/dev/null
    echo "[G1] gitleaks dir scan"
    gitleaks dir . --no-banner --redact

    echo "[B1] release build + strip + size check"
    swift build -c release --arch arm64 --product LoftApp \
        -Xswiftc -Osize -Xswiftc -gnone -Xswiftc -cross-module-optimization \
        -Xcc -Oz \
        -Xlinker -dead_strip -Xlinker -exported_symbol -Xlinker _main
    BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
    mkdir -p b1-bins
    cp "${BIN_DIR}/LoftApp" b1-bins/LoftApp
    xcrun clang -arch arm64 -Oz -mmacosx-version-min=14.0 -Wl,-dead_strip \
        -o b1-bins/loft scripts/loft-shim.c
    strip b1-bins/LoftApp b1-bins/loft
    chmod +x b1-bins/LoftApp b1-bins/loft
    app_size="$(stat -f%z b1-bins/LoftApp)"
    test "$app_size" -lt 10000000

    echo "[B1] standalone swift run loft smoke check"
    swift run loft --version >/dev/null

    echo "[L3] integration tests"
    swift test --filter LoftIntegrationTests

    echo "[L4] black-box E2E against B1 binary"
    LOFT_BIN="${snapshot}/b1-bins/loft" swift test --filter LoftE2ETests

    echo "[P1] package Loft.app + plist + arch + size check"
    bash "$snapshot/scripts/build.sh" --prebuilt-dir "${snapshot}/b1-bins" --no-sign
    APP="build/release/Loft.app"
    PLIST="${APP}/Contents/Info.plist"
    plutil -lint "$PLIST"
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")" = "LoftApp"
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")" = "com.nocoo.loft"
    test "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")" = "14.0"
    test "$(/usr/libexec/PlistBuddy -c 'Print :LSArchitecturePriority:0' "$PLIST")" = "arm64"
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$PLIST")" = "AppIcon"
    test -f "${APP}/Contents/Resources/AppIcon.icns"
    test "$(lipo -archs "${APP}/Contents/MacOS/LoftApp")" = "arm64"
    test "$(lipo -archs "${APP}/Contents/MacOS/loft")" = "arm64"
    bundle_bytes="$(find "$APP" -type f -exec stat -f%z {} + | awk '{sum+=$1} END {print sum+0}')"
    test "$bundle_bytes" -lt 10000000
    "${APP}/Contents/MacOS/loft" --version >/dev/null
    "${APP}/Contents/MacOS/loft" --skill >/dev/null
    popd >/dev/null
    cleanup
done

echo "Pre-push passed: B1 L3 L4 P1 G1"
