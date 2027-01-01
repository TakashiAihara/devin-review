#!/usr/bin/env bash
# Runs the "Write the diff and check out the head" step of review.yml inside a throwaway git
# repository whose worktree is at the merge commit, as actions/checkout leaves it.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Write the diff and check out the head"

repo="$work/repo"
pr="$work/rt/devin-review/pr"
c() { git -C "$repo" -c user.name=t -c user.email=t@example.com "$@"; }
mkdir -p "$repo"; git -C "$repo" init -q -b main
printf 'one\n' > "$repo/日本.txt"; printf 'b\n' > "$repo/base.txt"
c add .; c commit -q -m start
start=$(c rev-parse HEAD)
c checkout -q -b topic
printf 'one\ntwo\n' > "$repo/日本.txt"; c commit -q -am change
head=$(c rev-parse HEAD)
c checkout -q main
printf 'b2\n' > "$repo/base.txt"; c commit -q -am "main moves on"
base=$(c rev-parse HEAD)
c merge -q --no-edit topic
jq -n '{pull_request: {title: "題", body: null}}' > "$work/event.json"

# run_step <base> <head>
run_step() {
  rm -rf "$work/rt"; : > "$work/output"
  rc=0
  (cd "$repo" && RUNNER_TEMP="$work/rt" BASE_SHA="$1" HEAD_SHA="$2" GITHUB_EVENT_PATH="$work/event.json" GITHUB_OUTPUT="$work/output" \
    bash -eo pipefail "$work/step.sh") > "$work/step.out" 2>&1 || rc=$?
}

c config diff.noprefix true
run_step "$base" "$head"
check "a base that moved on: the diff holds the pull request's change only" '[ "$rc" = 0 ] && grep -qx "+two" "$pr/pr.diff" && ! grep -q "base.txt" "$pr/pr.diff"'
check "a non-ASCII path and a config without prefixes: the header is still +++ b/ and the path unquoted" 'grep -qx "+++ b/日本.txt" "$pr/pr.diff"'
check "the size of the diff is written: one file, one line added" '[ "$(cat "$work/rt/devin-review/diffstat")" = "1 1 0" ]'
check "the merge base is handed to the later steps" '[ "$(cat "$work/output")" = "merge_base=$start" ]'
check "the worktree is at the head, not the merge commit" '[ "$(c rev-parse HEAD)" = "$head" ] && [ "$(cat "$repo/base.txt")" = b ]'
check "no description: pr.md holds the title" '[ "$(head -n 1 "$pr/pr.md")" = "# 題" ] && ! grep -q null "$pr/pr.md"'

printf 'a\0b' > "$repo/bin.dat"; c add .; c commit -q -m binary
run_step "$start" "$(c rev-parse HEAD)"
check "a binary file: counted as a file with no lines" '[ "$rc" = 0 ] && [ "$(cat "$work/rt/devin-review/diffstat")" = "2 1 0" ]'
c checkout -q "$head"

run_step "$start" "$start"
check "nothing changed: fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out"'
run_step 0000000000000000000000000000000000000001 "$head"
check "an unknown base: fails and writes no diff" '[ "$rc" != 0 ] && [ ! -e "$pr/pr.diff" ]'

finish
