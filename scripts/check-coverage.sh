#!/bin/bash
set -euo pipefail

MIN_LINES=${1:-90}
MIN_FUNCS=${2:-90}
MIN_REGIONS=${3:-85}

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

CODECOV_JSON="$(swift test --show-codecov-path 2>/dev/null || true)"
if [ -z "$CODECOV_JSON" ] || [ ! -f "$CODECOV_JSON" ]; then
    echo "Coverage data not found at: ${CODECOV_JSON:-<empty>}" >&2
    exit 1
fi

echo "Checking code coverage (lines>=${MIN_LINES}%, functions>=${MIN_FUNCS}%, regions>=${MIN_REGIONS}%)"

EXCLUDE_REGEX='(/Sources/LoftApp/|/Tests/|/\.build/|/Skill/EmbeddedSkill\.swift$|/Sources/LoftCLI/main\.(swift|c)$)'

STATS="$(jq -r --arg re "$EXCLUDE_REGEX" '
    [.data[0].files[] | select(.filename | test($re) | not)]
    | {
        files: length,
        l_cov: (map(.summary.lines.covered) | add // 0),
        l_tot: (map(.summary.lines.count) | add // 0),
        f_cov: (map(.summary.functions.covered) | add // 0),
        f_tot: (map(.summary.functions.count) | add // 0),
        r_cov: (map(.summary.regions.covered) | add // 0),
        r_tot: (map(.summary.regions.count) | add // 0)
      }
    | "\(.files) \(.l_cov) \(.l_tot) \(.f_cov) \(.f_tot) \(.r_cov) \(.r_tot)"
' "$CODECOV_JSON")"

read -r FILES L_COV L_TOT F_COV F_TOT R_COV R_TOT <<< "$STATS"
if [ "$FILES" -eq 0 ] || [ "$L_TOT" -eq 0 ] || [ "$F_TOT" -eq 0 ] || [ "$R_TOT" -eq 0 ]; then
    echo "Coverage report has zero denominator (files=${FILES}, lines=${L_TOT}, funcs=${F_TOT}, regions=${R_TOT})" >&2
    exit 1
fi

L_PCT="$(awk -v c="$L_COV" -v t="$L_TOT" 'BEGIN { printf "%.2f", (c / t) * 100 }')"
F_PCT="$(awk -v c="$F_COV" -v t="$F_TOT" 'BEGIN { printf "%.2f", (c / t) * 100 }')"
R_PCT="$(awk -v c="$R_COV" -v t="$R_TOT" 'BEGIN { printf "%.2f", (c / t) * 100 }')"

failed=0
if [ $((L_COV * 100)) -lt $((L_TOT * MIN_LINES)) ]; then
    echo "Lines coverage ${L_PCT}% (${L_COV}/${L_TOT}) < ${MIN_LINES}%" >&2
    failed=1
fi
if [ $((F_COV * 100)) -lt $((F_TOT * MIN_FUNCS)) ]; then
    echo "Functions coverage ${F_PCT}% (${F_COV}/${F_TOT}) < ${MIN_FUNCS}%" >&2
    failed=1
fi
if [ $((R_COV * 100)) -lt $((R_TOT * MIN_REGIONS)) ]; then
    echo "Regions coverage ${R_PCT}% (${R_COV}/${R_TOT}) < ${MIN_REGIONS}%" >&2
    failed=1
fi

if [ "$failed" -ne 0 ]; then
    jq -r \
        --arg re "$EXCLUDE_REGEX" \
        --argjson minL "$MIN_LINES" \
        --argjson minF "$MIN_FUNCS" \
        --argjson minR "$MIN_REGIONS" '
        .data[0].files[]
        | select(.filename | test($re) | not)
        | select(.summary.lines.percent < $minL or .summary.functions.percent < $minF or .summary.regions.percent < $minR)
        | "  L:\(.summary.lines.percent | floor)% F:\(.summary.functions.percent | floor)% R:\(.summary.regions.percent | floor)%  \(.filename)"
    ' "$CODECOV_JSON" >&2
    exit 1
fi

echo "Coverage OK across ${FILES} files: lines=${L_PCT}% (${L_COV}/${L_TOT}), functions=${F_PCT}% (${F_COV}/${F_TOT}), regions=${R_PCT}% (${R_COV}/${R_TOT})"
