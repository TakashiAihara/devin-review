#!/usr/bin/env bash
# Runs the "Collect the logs" step of review.yml on a Devin home built here and checks what ends
# up in the bundle that would be uploaded.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Collect the logs"

home="$work/rt/devin-review/home"
bundle="$work/rt/devin-review/logs"
cli="$home/.local/share/devin/cli"
key=sk-DISTINCT_9f3a-key

run_step() {
  rm -rf "$work/rt"
  mkdir -p "$cli/logs" "$home/out"
  printf 'x\0session %s\0y' "not-the-secret" > "$cli/sessions.db"
  printf 'wal' > "$cli/sessions.db-wal"
  printf 'log line\n' > "$cli/logs/a.log"
  printf 'reply\n' > "$home/out/reply.md"
  printf 'err\n' > "$home/out/stderr.log"
  printf 'windsurf_api_key = "%s"\n' "$key" > "$home/.local/share/devin/credentials.toml"
  printf 'not collected\n' > "$home/prompt.md"
}
# go <the secret as the step gets it> [a directory to put first on PATH] [OTEL_AUTHORIZATION] [otel-logs-endpoint]
go() {
  rc=0
  PATH="${2:+$2:}$PATH" RUNNER_TEMP="$work/rt" DEVIN_API_KEY="$1" OTEL_AUTHORIZATION="${3:-}" OTEL_LOGS_ENDPOINT="${4-${3:+https://otel.example.com/v1/logs}}" bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
}

run_step
go "  $key"$'\r\n'
check "no key in the files: exits 0" '[ "$rc" = 0 ]'
check "no key in the files: the sessions database with its wal, the logs and out/ are in the bundle" \
  '[ "$(cd "$bundle" && find . -type f | LC_ALL=C sort | tr "\n" " ")" = "./logs/a.log ./out/reply.md ./out/stderr.log ./sessions.db ./sessions.db-wal " ]'

run_step
rm -rf "$cli" "$home/out"
go "$key"
check "nothing to collect: exits 0 and the bundle is empty" '[ "$rc" = 0 ] && [ -d "$bundle" ] && [ -z "$(find "$bundle" -type f)" ]'

for where in "$cli/sessions.db" "$cli/logs/a.log" "$home/out/stderr.log"; do
  run_step
  printf 'a\0b%s\0c' "$key" >> "$where"
  go "$key"
  check "key inside $(basename "$where"): fails, deletes the bundle and names no key" \
    '[ "$rc" = 1 ] && [ ! -e "$bundle" ] && grep -q "^::error::" "$work/step.out" && ! grep -q "9f3a" "$work/step.out"'
done

run_step
printf '%s' "$key" >> "$home/out/reply.md"
go " $key "$'\n'
check "key in the files, the secret given with whitespace around it: still found" '[ "$rc" = 1 ] && [ ! -e "$bundle" ]'

run_step
ln -s "$home/.local/share/devin/credentials.toml" "$home/out/link"
go "$key"
check "a symlink to the credentials file in out/: its content is checked, so the bundle is deleted" '[ "$rc" = 1 ] && [ ! -e "$bundle" ]'

run_step
printf 'a\0botel-7c1d\0c' >> "$cli/sessions.db"
go "$key" '' $'Bearer otel-7c1d\r\n'
check "the OTEL_AUTHORIZATION token without its scheme in the files: fails, deletes the bundle and names no token" \
  '[ "$rc" = 1 ] && [ ! -e "$bundle" ] && grep -q "^::error::" "$work/step.out" && ! grep -q "7c1d" "$work/step.out"'

run_step
printf 'Bearer\n' >> "$cli/logs/a.log"
go "$key" '' $'Bearer otel-7c1d\r\n'
check "an OTEL_AUTHORIZATION that is not in the files, a line break after it: exits 0" '[ "$rc" = 0 ] && [ -d "$bundle" ]'

run_step
printf '%s' "$key" >> "$home/out/reply.md"
go "$key" '' 'Bearer otel-7c1d'
check "only the Devin key in the files, both secrets set: fails and deletes the bundle" '[ "$rc" = 1 ] && [ ! -e "$bundle" ]'

run_step
go "$key" '' 'Bearer line' ''
check "no endpoint and a secret whose value is an ordinary word in the logs: exits 0" '[ "$rc" = 0 ] && [ -d "$bundle" ]'

mkdir "$work/failgrep"
printf '#!/bin/sh\nexit 2\n' > "$work/failgrep/grep"; chmod +x "$work/failgrep/grep"
run_step
go "$key" "$work/failgrep"
check "the search itself fails: treated as a match, so the bundle is deleted and the step fails" '[ "$rc" = 1 ] && [ ! -e "$bundle" ] && grep -q "^::error::" "$work/step.out"'

run_step
go $' \t\n'
check "a secret of only whitespace: nothing to look for, exits 0" '[ "$rc" = 0 ] && [ -d "$bundle" ]'

findings="$work/rt/devin-review/findings.json"

run_step
printf '[{"path":"a","body":"clean"}]\n' > "$findings"
go "$key"
check "findings without the key: exits 0 and the file stays for the upload" '[ "$rc" = 0 ] && [ -f "$findings" ] && [ -d "$bundle" ]'

run_step
go "$key"
check "no findings file (the step before it failed): exits 0" '[ "$rc" = 0 ] && [ -d "$bundle" ]'

run_step
printf '[{"path":"a","body":"x %s y"}]\n' "$key" > "$findings"
go "$key"
check "key in findings.json: fails, deletes the findings and the bundle, and names no key" \
  '[ "$rc" = 1 ] && [ ! -e "$findings" ] && [ ! -e "$bundle" ] && grep -q "^::error::" "$work/step.out" && ! grep -q "9f3a" "$work/step.out"'

run_step
mkdir -p "$work/rt/devin-review/pr"
printf '+%s\n' "$key" > "$work/rt/devin-review/pr/pr.diff"
printf '[]\n' > "$findings"
go "$key"
check "key in the diff: fails and deletes the diff, the findings and the bundle" \
  '[ "$rc" = 1 ] && [ ! -e "$work/rt/devin-review/pr/pr.diff" ] && [ ! -e "$findings" ] && [ ! -e "$bundle" ] && ! grep -q "9f3a" "$work/step.out"'

wf="$root/.github/workflows/review.yml"
step_index() { yq ".jobs.review.steps | to_entries | .[] | select($1) | .key" "$wf"; }
collect_i=$(step_index '.value.name == "Collect the logs"')
upload_i=$(step_index '.value.with.name == "devin-review-findings-${{ steps.inputs.outputs.slug }}"')
check "the findings upload comes after the collect step" '[ -n "$collect_i" ] && [ -n "$upload_i" ] && [ "$collect_i" -lt "$upload_i" ]'
check "the findings upload runs only when the collect step succeeded" \
  '[ "$(yq ".jobs.review.steps[$upload_i].if" "$wf")" = "steps.collect.outcome == '"'"'success'"'"'" ]'
check "the findings are kept 7 days" '[ "$(yq ".jobs.review.steps[$upload_i].with.retention-days" "$wf")" = 7 ]'

finish
