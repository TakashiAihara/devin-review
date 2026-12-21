#!/usr/bin/env bash
# Runs the "Read the findings" step of review.yml on replies of every shape, inside a throwaway
# git repository.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Read the findings"

repo="$work/repo"
reply="$work/rt/devin-review/home/out/reply.md"
result="$work/rt/devin-review/findings.json"

rm -rf "$repo"; mkdir -p "$repo/src"
git -C "$repo" init -q
: > "$repo/src/a.txt"; : > "$repo/src/b.txt"
git -C "$repo" add src/a.txt src/b.txt
# On disk but not in the index.
: > "$repo/src/new.txt"

# run_step <the reply file's content>
run_step() {
  rm -rf "$work/rt"
  mkdir -p "$(dirname "$reply")"
  printf '%s' "$1" > "$reply"
  rc=0
  : > "$work/summary.md"
  (cd "$repo" && RUNNER_TEMP="$work/rt" GITHUB_STEP_SUMMARY="$work/summary.md" bash -eo pipefail "$work/step.sh") > "$work/step.out" 2>&1 || rc=$?
}
# json_is <expected compact JSON>: findings.json holds exactly this.
json_is() { [ "$(jq -c . "$result")" = "$1" ]; }
# rejects <name> <reply>: the step fails, files nothing and prints the reply.
rejects() {
  run_step "$2"
  check "$1: fails with an error annotation and writes no findings" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out" && [ ! -e "$result" ]'
  check "$1: the reply is printed" 'grep -qF "REPLYMARK" "$work/step.out"'
}

a1='{"path": "src/a.txt", "line": 3, "severity": "high", "title": "Title A", "body": "Body A"}'
b1='{"path": "src/b.txt", "line": 1, "severity": "low", "title": "Title B", "body": "Body B"}'

run_step "I read the code first.

\`\`\`json
[$a1, $b1]
\`\`\`"
check "prose then a json block: parses and keeps both findings in order" \
  '[ "$rc" = 0 ] && json_is "[{\"path\":\"src/a.txt\",\"line\":3,\"severity\":\"high\",\"title\":\"Title A\",\"body\":\"Body A\"},{\"path\":\"src/b.txt\",\"line\":1,\"severity\":\"low\",\"title\":\"Title B\",\"body\":\"Body B\"}]"'
check "prose then a json block: the log counts them" 'grep -qx "2 findings read, 0 dropped, 2 kept" "$work/step.out"'

run_step "\`\`\`json
[$b1]
\`\`\`
Correction:
\`\`\`json
[$a1]
\`\`\`"
check "two json blocks: the last one is taken" '[ "$rc" = 0 ] && json_is "[{\"path\":\"src/a.txt\",\"line\":3,\"severity\":\"high\",\"title\":\"Title A\",\"body\":\"Body A\"}]"'

run_step "\`\`\`JSON
[$a1]
\`\`\`"
check "an upper-case JSON fence: the block is read" '[ "$rc" = 0 ] && json_is "[{\"path\":\"src/a.txt\",\"line\":3,\"severity\":\"high\",\"title\":\"Title A\",\"body\":\"Body A\"}]"'

run_step '[]'
check "[] as the whole reply: zero findings" '[ "$rc" = 0 ] && json_is "[]" && grep -qx "0 findings read, 0 dropped, 0 kept" "$work/step.out"'

run_step '```json
[]
```'
check "[] in a json block: zero findings" '[ "$rc" = 0 ] && json_is "[]"'

run_step "[$a1]"
check "no fence: the whole reply is the array" '[ "$rc" = 0 ] && json_is "[{\"path\":\"src/a.txt\",\"line\":3,\"severity\":\"high\",\"title\":\"Title A\",\"body\":\"Body A\"}]"'

run_step '```json
[{"path": "src/a.txt", "line": 3, "severity": "high", "title": "  padded title  ", "body": "B"}]
```'
check "a title with surrounding spaces: it is trimmed" '[ "$rc" = 0 ] && jq -e ".[0].title == \"padded title\"" "$result" > /dev/null'

title200=$(head -c 200 /dev/zero | tr '\0' 'x')
run_step "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"high\", \"title\": \"  $title200  \", \"body\": \"B\"}]
\`\`\`"
check "a title of exactly 200 characters after trimming: accepted" '[ "$rc" = 0 ] && [ "$(jq ".[0].title | length" "$result")" = 200 ]'

title200ja=$(printf 'あ%.0s' $(seq 200))
run_step "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"high\", \"title\": \"$title200ja\", \"body\": \"B\"}]
\`\`\`"
check "a Japanese title of exactly 200 characters (600 bytes): accepted" '[ "$rc" = 0 ] && [ "$(jq ".[0].title | length" "$result")" = 200 ]'

body60000=$(head -c 60000 /dev/zero | tr '\0' 'x')
run_step "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"high\", \"title\": \"T\", \"body\": \"$body60000\"}]
\`\`\`"
check "a body of exactly 60000 characters: accepted" '[ "$rc" = 0 ] && [ "$(jq ".[0].body | length" "$result")" = 60000 ]'

rejects "not JSON" 'REPLYMARK I could not finish.'
rejects "an object instead of an array" '```json
{"findings": []}
```
REPLYMARK'
rejects "a bad severity" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"critical\", \"title\": \"T\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a missing severity" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"title\": \"T\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a missing title" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "an empty title" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"title\": \"   \", \"body\": \"REPLYMARK\"}]
\`\`\`"
title201=$(head -c 201 /dev/zero | tr '\0' 'x')
rejects "a Japanese title of 201 characters" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"title\": \"${title200ja}あ\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a title over 200 characters" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"title\": \"$title201\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a title with a line break" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"title\": \"line one\\nline two\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a title with a tab" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"title\": \"a\\tb\", \"body\": \"REPLYMARK\"}]
\`\`\`"
body60001="REPLYMARK$(head -c 59992 /dev/zero | tr '\0' 'x')"
rejects "a body over 60000 characters" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"title\": \"T\", \"body\": \"$body60001\"}]
\`\`\`"
rejects "a line of 0" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 0, \"severity\": \"low\", \"title\": \"T\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a fractional line" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 1.5, \"severity\": \"low\", \"title\": \"T\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a line given as a string" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": \"3\", \"severity\": \"low\", \"title\": \"T\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a path that is not a string" "\`\`\`json
[{\"path\": 7, \"line\": 3, \"severity\": \"low\", \"title\": \"T\", \"body\": \"REPLYMARK\"}]
\`\`\`"
rejects "a missing body" "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 3, \"severity\": \"low\", \"title\": \"T\", \"REPLYMARK\": 1}]
\`\`\`"
rejects "an element that is not an object" '```json
["REPLYMARK"]
```'
rejects "an unterminated json block" '```json
[]
REPLYMARK'

rejects "a reply holding a workflow command" '::error::planted
REPLYMARK'
check "a reply holding a workflow command: it is printed after commands are stopped, not before" \
  '[ "$(grep -n "^::stop-commands::" "$work/step.out" | cut -d: -f1)" -lt "$(grep -n "^::error::planted$" "$work/step.out" | cut -d: -f1)" ] && [ "$(grep -n "^::error::planted$" "$work/step.out" | cut -d: -f1)" -lt "$(grep -n "^REPLYMARK$" "$work/step.out" | cut -d: -f1)" ]'
check "a reply holding a workflow command: commands are stopped around the printed reply" \
  '[ "$(grep -c "^::stop-commands::[0-9a-f]\{32\}$" "$work/step.out")" = 1 ] && [ "$(tail -n 1 "$work/step.out")" = "::$(sed -n "s/^::stop-commands:://p" "$work/step.out")::" ]'

rm -rf "$work/rt"
rc=0
(cd "$repo" && RUNNER_TEMP="$work/rt" bash -eo pipefail "$work/step.sh") > "$work/step.out" 2>&1 || rc=$?
check "no reply file: fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out"'

new1='{"path": "src/new.txt", "line": 1, "severity": "low", "title": "Title N", "body": "Body N"}'
dir1='{"path": "src", "line": 1, "severity": "low", "title": "Title D", "body": "Body D"}'
glob1='{"path": "src/*.txt", "line": 1, "severity": "low", "title": "Title G", "body": "Body G"}'
none1='{"path": "src/none.txt", "line": 1, "severity": "low", "title": "Title X", "body": "Body X"}'
empty1='{"path": "", "line": 1, "severity": "low", "title": "Title E", "body": "Body E"}'
run_step "\`\`\`json
[$new1, $a1, $dir1, $glob1, $none1, $empty1]
\`\`\`"
check "paths that are not a tracked file (untracked, a directory, a glob, missing, empty): dropped, the tracked one kept" \
  '[ "$rc" = 0 ] && json_is "[{\"path\":\"src/a.txt\",\"line\":3,\"severity\":\"high\",\"title\":\"Title A\",\"body\":\"Body A\"}]"'
check "paths that are not a tracked file: the log counts the drops" 'grep -qx "6 findings read, 5 dropped, 1 kept" "$work/step.out"'
check "paths that are not a tracked file: the step summary counts the drops" 'grep -qx "devin-review: 6 findings read, 5 dropped, 1 kept" "$work/summary.md"'

run_step "\`\`\`json
[{\"path\": \"/repo/src/a.txt\", \"line\": 3, \"severity\": \"high\", \"title\": \"Title A\", \"body\": \"Body A\"}, {\"path\": \"./src/b.txt\", \"line\": 1, \"severity\": \"low\", \"title\": \"Title B\", \"body\": \"Body B\"}, {\"path\": \"/repo/src/new.txt\", \"line\": 1, \"severity\": \"low\", \"title\": \"Title N\", \"body\": \"Body N\"}]
\`\`\`"
check "paths written as /repo/x and ./x: stripped and kept, an untracked one still dropped" \
  '[ "$rc" = 0 ] && json_is "[{\"path\":\"src/a.txt\",\"line\":3,\"severity\":\"high\",\"title\":\"Title A\",\"body\":\"Body A\"},{\"path\":\"src/b.txt\",\"line\":1,\"severity\":\"low\",\"title\":\"Title B\",\"body\":\"Body B\"}]" && grep -qx "3 findings read, 1 dropped, 2 kept" "$work/step.out"'

run_step "\`\`\`json
[{\"path\": \"src/a.txt\", \"line\": 1.0, \"severity\": \"low\", \"title\": \"T\", \"body\": \"B\"}]
\`\`\`"
check "a line written as 1.0: becomes 1" '[ "$rc" = 0 ] && grep -qF "\"line\":1," "$result" && ! grep -qF "1.0" "$result"'

run_step "\`\`\`json
[$new1]
\`\`\`"
check "every finding dropped: exits 0 with an empty list" '[ "$rc" = 0 ] && json_is "[]"'

finish
