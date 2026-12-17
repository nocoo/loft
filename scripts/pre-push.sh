#!/bin/bash
# Pre-push gate: B1 Build + L3 Integration + L4 E2E + P1 Package + G1 Secrets on target OIDs.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:${PATH:-}"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

ZERO_OID="0000000000000000000000000000000000000000"
repo=$(git rev-parse --show-toplevel)
script_dir="$(cd "$(dirname "$0")" && pwd)"

oids=()
while read -r local_ref local_oid _remote_ref _remote_oid; do
    if [ -z "${local_oid:-}" ] || [ "$local_oid" = "$ZERO_OID" ]; then
        continue
    fi
    oids+=("$local_oid")
done

if [ ${#oids[@]} -eq 0 ]; then
    echo "Pre-push: delete-only push, skipping checks."
    exit 0
fi

for oid in "${oids[@]}"; do
    echo "=== Pre-push: verifying OID $oid ==="
    snapshot=$(mktemp -d /tmp/loft-push-XXXXXX)
    trap 'rm -rf "$snapshot"' EXIT
    git -C "$repo" archive "$oid" | tar -x -C "$snapshot"

    pushd "$snapshot" >/dev/null
    echo "▶ [G1] Running gitleaks..."
    gitleaks dir . --no-banner --redact

    echo "▶ [B1] Building release binaries..."
    swift build -c release
    BIN_DIR="$(swift build -c release --show-bin-path)"

    echo "▶ [L3] Running Integration tests..."
    swift test --filter LoftIntegrationTests

    echo "▶ [L4] Running E2E tests against B1 binary..."
    LOFT_BIN="${BIN_DIR}/loft" swift test --filter LoftE2ETests

    echo "▶ [P1] Packaging and smoke checking Loft.app..."
    bash "$snapshot/scripts/build.sh" --prebuilt-dir "$BIN_DIR" --no-sign
    test -x "build/release/Loft.app/Contents/MacOS/LoftApp"
    test -x "build/release/Loft.app/Contents/MacOS/loft"
    "build/release/Loft.app/Contents/MacOS/loft" --skill >/dev/null
    popd >/dev/null
    rm -rf "$snapshot"
    trap - EXIT
done

echo "=== Pre-push passed: B1 ✓ L3 ✓ L4 ✓ P1 ✓ G1 ✓ ==="
