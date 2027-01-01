#!/usr/bin/env bash
# Sourced by the tests: extracts a step of review.yml by name and counts checks.
# Variables the parent session exports (a runner sets all of these) are inherited by the steps
# run here unless unset, so they are unset below and each test passes what its step reads.

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT

unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
unset RUNNER_TEMP GITHUB_WORKSPACE GITHUB_OUTPUT GITHUB_STEP_SUMMARY GITHUB_RUN_ID GITHUB_SERVER_URL DEVIN_API_PAT DEVIN_API_KEY OTEL_LOGS_ENDPOINT OTEL_AUTHORIZATION
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# extract <job> <step name>: writes the step's script to $work/step.sh. The step has to name
# shell: bash, which runs it with pipefail as the tests do.
extract() {
  local wf="$root/.github/workflows/review.yml"
  yq ".jobs.$1.steps[] | select(.name == \"$2\") | .run" "$wf" > "$work/step.sh"
  [ "$(cat "$work/step.sh")" != null ] && [ -s "$work/step.sh" ] || { echo "no '$2' step in review.yml"; exit 1; }
  [ "$(yq ".jobs.$1.steps[] | select(.name == \"$2\") | .shell" "$wf")" = bash ] || { echo "the '$2' step must name shell: bash"; exit 1; }
  if grep -qF '${{' "$work/step.sh"; then echo "the '$2' step interpolates an expression into its script; pass it through env"; exit 1; fi
}

fails=0
ok() { echo "ok - $1"; }
ng() { echo "NOT OK - $1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else ng "$1"; fi; }
finish() { [ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }; echo "all passed"; }
