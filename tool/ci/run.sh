#!/usr/bin/env bash
# Runs mutant with the action's inputs and exposes the results as
# step outputs. The exit code is the tool's (2 = below threshold).
set -uo pipefail

read -r -a args <<< "${SCOPE_ARGS:-}"
[[ -n "${THRESHOLD:-}" ]] && args+=(--threshold "$THRESHOLD")
[[ "${ANNOTATIONS:-true}" == "true" ]] && args+=(--github)
[[ -n "${FLUTTER_CMD:-}" ]] && args+=(--flutter "$FLUTTER_CMD")
read -r -a extra <<< "${EXTRA_ARGS:-}"

log="${RUNNER_TEMP:-/tmp}/mutant_stdout.txt"
mutant run "${args[@]}" ${extra[@]+"${extra[@]}"} --report-dir "$REPORT_DIR" | tee "$log"
code=${PIPESTATUS[0]}

# The last stdout line is the machine-readable result.
result=$(grep '^{' "$log" | tail -n 1 || true)
if [[ -n "$result" ]] && command -v jq >/dev/null; then
  {
    echo "report=$(jq -r '.report // empty' <<< "$result")"
    echo "score=$(jq -r '.summary.score // empty' <<< "$result")"
    echo "survived=$(jq -r '.summary.survived // empty' <<< "$result")"
    echo "no-coverage=$(jq -r '.summary.noCoverage // empty' <<< "$result")"
  } >> "$GITHUB_OUTPUT"
fi
exit "$code"
