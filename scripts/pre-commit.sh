#!/bin/bash
# Pre-commit gate: staged G1 Secrets + index snapshot S1/S2/S3 + L1 Unit + 90/90/85 coverage.
set -euo pipefail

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

echo "[G1] gitleaks staged scan"
command -v gitleaks >/dev/null 2>&1 || { echo "gitleaks not installed" >&2; exit 1; }
gitleaks protect --staged --no-banner --redact

staged_files="$(git diff --cached --name-only)"
docs_only=1
if [ -z "$staged_files" ]; then
    docs_only=0
else
    while IFS= read -r file; do
        [ -z "$file" ] && continue
        case "$file" in
            *.md|*.txt|LICENSE)
                ;;
            *)
                docs_only=0
                break
                ;;
        esac
    done <<< "$staged_files"
fi
if [ "$docs_only" -eq 1 ]; then
    echo "Pre-commit passed (docs-only fast path): G1"
    exit 0
fi

snapshot="$(mktemp -d /tmp/loft-idx-XXXXXX)"
git checkout-index --all --prefix="$snapshot/"
repo="$(git rev-parse --show-toplevel)"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

module_cache="$repo/.build/loft-precommit-module-cache"
mkdir -p "$module_cache"
export CLANG_MODULE_CACHE_PATH="$module_cache"

cd "$snapshot"

if [ -d ".github/workflows" ]; then
    echo "[S3] actionlint"
    command -v actionlint >/dev/null 2>&1 || { echo "actionlint not installed" >&2; exit 1; }
    actionlint -shellcheck= -pyflakes= .github/workflows/*.yml
fi

echo "[S2] swiftlint --strict"
command -v swiftlint >/dev/null 2>&1 || { echo "swiftlint not installed" >&2; exit 1; }
swiftlint lint --strict

echo "[S1] swift build --build-tests -Xswiftc -warnings-as-errors"
swift build --build-tests -Xswiftc -warnings-as-errors

echo "[L1] unit tests + coverage (90/90/85)"
swift test --enable-code-coverage --filter LoftCoreTests
bash scripts/check-coverage.sh 90 90 85

echo "Pre-commit passed: S1 S2 S3 G1 L1"
