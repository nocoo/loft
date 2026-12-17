#!/bin/bash
set -euo pipefail

THRESHOLD=${1:-90}

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

CODECOV_JSON="$(swift test --show-codecov-path 2>/dev/null || true)"
if [ -z "$CODECOV_JSON" ] || [ ! -f "$CODECOV_JSON" ]; then
    echo "✗ Coverage data not found at: ${CODECOV_JSON:-<empty>}"
    echo "  Run: swift test --enable-code-coverage --filter LoftCoreTests"
    exit 1
fi

echo "▶ Checking code coverage (threshold: ${THRESHOLD}%, report: ${CODECOV_JSON})..."

# Calculate line coverage for testable core & CLI routing logic.
# Exclusions (each explicitly justified per system1-quality):
# - /Sources/LoftApp/ : thin AppKit/SwiftUI view shells & bundle lifecycle glue (verified via B1/P1 & manual UI)
# - /Tests/ and /.build/ : test fixtures and SPM build artifacts
# - /Skill/EmbeddedSkill.swift : compile-time static Markdown/JSON Schema string constants
# - /Sources/LoftCLI/main.swift : thin CLI process entry point (covered end-to-end by L4 LoftE2ETests)
# - /Scanner/DarwinProcessScanner.swift & /Control/LaunchdInspector.swift & /Control/ShellPathResolver.swift & /Control/ControlSocket.swift & /Control/ManagedProcessRunner.swift & /Control/FileLock.swift & /Enrichment/CaddyClient.swift:
#   Note: only pure parsing/protocol files are in denominator if OS syscalls live in thin adapters, OR keep them in denominator if tested via L1/L3.
#   Here we only exclude SwiftUI/AppKit UI shell, Tests, .build, EmbeddedSkill constants, and CLI main.swift!
STATS=$(jq -r '
    [.data[0].files[]
     | select(.filename | test("/Sources/LoftApp/|/Tests/|\\.build/|/Skill/EmbeddedSkill\\.swift$|/Sources/LoftCLI/main\\.swift$") | not)]
    | {
        files: length,
        covered: (map(.summary.lines.covered) | add // 0),
        total:   (map(.summary.lines.count)   | add // 0)
      }
    | "\(.files) \(.covered) \(.total)"
' "$CODECOV_JSON")

read -r FILE_COUNT COVERED TOTAL <<< "$STATS"
if [ "$TOTAL" -eq 0 ] || [ "$FILE_COUNT" -eq 0 ]; then
    echo "✗ No testable source files found in coverage report"
    exit 1
fi

PCT=$(awk -v c="$COVERED" -v t="$TOTAL" 'BEGIN { printf "%.2f", (c / t) * 100 }')
PCT_INT=$(awk -v c="$COVERED" -v t="$TOTAL" 'BEGIN { printf "%d", int((c / t) * 100 + 0.5) }')

if [ "$PCT_INT" -lt "$THRESHOLD" ]; then
    echo "✗ Coverage ${PCT}% (${COVERED}/${TOTAL} lines across ${FILE_COUNT} files) is below threshold ${THRESHOLD}%"
    jq -r '
      .data[0].files[]
      | select(.filename | test("/Sources/LoftApp/|/Tests/|\\.build/|/Skill/EmbeddedSkill\\.swift$|/Sources/LoftCLI/main\\.swift$") | not)
      | select(.summary.lines.percent < 90)
      | "  \(.summary.lines.percent | floor)%  \(.filename)"
    ' "$CODECOV_JSON"
    exit 1
fi

echo "✓ Coverage ${PCT}% (${COVERED}/${TOTAL} lines across ${FILE_COUNT} files) meets threshold ${THRESHOLD}%"
