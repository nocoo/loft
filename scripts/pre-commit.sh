#!/bin/bash
# Pre-commit gate: staged G1 Secrets + index snapshot S1/S2/S3 + L1 Unit + 90% coverage.
set -euo pipefail

echo "=== Pre-commit: S1, S2, S3, G1, L1 ==="

snapshot=""
cleanup() {
    local status=$?
    trap - EXIT INT TERM HUP
    if [ -n "${snapshot:-}" ]; then
        rm -rf "$snapshot" || :
        snapshot=""
    fi
    exit "$status"
}
trap cleanup EXIT
trap "exit 130" INT
trap "exit 143" TERM
trap "exit 129" HUP

export PATH="/opt/homebrew/bin:/usr/local/bin:${PATH:-}"
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

echo "▶ [G1] Running gitleaks (staged)..."
command -v gitleaks >/dev/null 2>&1 || { echo "✗ gitleaks not installed" >&2; exit 1; }
gitleaks protect --staged --no-banner --redact
echo "✓ [G1] gitleaks passed"

snapshot=$(mktemp -d /tmp/loft-idx-XXXXXX)
git checkout-index --all --prefix="$snapshot/"
repo=$(git rev-parse --show-toplevel)
script_dir="$(cd "$(dirname "$0")" && pwd)"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

module_cache="$repo/.build/loft-precommit-module-cache"
mkdir -p "$module_cache"
export CLANG_MODULE_CACHE_PATH="$module_cache"

cd "$snapshot"

if command -v actionlint >/dev/null 2>&1 && [ -d ".github/workflows" ]; then
    echo "▶ [S3] Running actionlint..."
    actionlint -shellcheck= -pyflakes= .github/workflows/*.yml
    echo "✓ [S3] actionlint passed"
fi

echo "▶ [S2] Running SwiftLint (strict)..."
command -v swiftlint >/dev/null 2>&1 || { echo "✗ swiftlint not installed" >&2; exit 1; }
swiftlint lint --strict
echo "✓ [S2] SwiftLint passed"

echo "▶ [S1 + L1] Running unit tests with coverage..."
swift test --enable-code-coverage --filter LoftCoreTests
"$script_dir/check-coverage.sh" 90

echo "=== Pre-commit passed: S1 ✓ S2 ✓ S3 ✓ G1 ✓ L1 ✓ ==="
