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
check "paths that are not a tracked file: the count dropped is left for the post job" '[ "$(cat "$work/rt/devin-review/dropped")" = 5 ]'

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
check "every finding dropped: exits 0 with an empty list" '[ "$rc" = 0 ] && json_is "[]" && [ "$(cat "$work/rt/devin-review/dropped")" = 1 ]'

# "Check that the diff was read", on session databases shaped like Devin's.
extract review "Check that the diff was read"
repo="$work/counted"
db="$work/rt/devin-review/home/.local/share/devin/cli/sessions.db"
mkdir -p "$repo"
git -C "$repo" init -q
for f in a b c d e; do : > "$repo/$f.txt"; done
git -C "$repo" add .
# The checkout is the working directory, and it may hold a file named like a Python module.
echo 'raise SystemExit(9)' > "$repo/json.py"

# call <id> <tool> <arguments as JSON>; result <id> <content>: one chat_message row each.
call() { jq -nc --arg id "$1" --arg n "$2" --argjson a "$3" '{role: "assistant", content: "", tool_calls: [{id: $id, name: $n, arguments: $a, index: 0, kind: "function"}]}'; }
result() { jq -nc --arg id "$1" --arg c "$2" '{role: "tool", tool_call_id: $id, content: $c}'; }
view='<file-view path="/repo/x">text'
# diff_view <start> <end> <total>: a read of the diff, with the range Devin 3000.17.27 puts in the tag.
diff_view() { printf '<file-view path="/pr/pr.diff" start_line="%s" end_line="%s" total_lines="%s">\n   1|text' "$1" "$2" "$3"; }
whole=$(diff_view 1 10 10)
read_of() { call "$1" read "{\"file_path\": \"$2\"}"; }

# new_db [rows...]: the database with one message_nodes row per argument. With wal=1 the table and
# the rows stay in the -wal file, as when the writer did not checkpoint.
new_db() {
  rm -rf "$work/rt"; mkdir -p "$(dirname "$db")" "$work/rt/devin-review/home/out"
  echo "3 40 7" > "$work/rt/devin-review/diffstat"; echo "${ran:-2 95}" > "$work/rt/devin-review/home/out/run"
  WAL=${wal:-} EARLIER=${earlier:-0} python3 -I -c '
import os, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
if os.environ["WAL"]:
    con.execute("PRAGMA journal_mode=WAL")
    con.execute("PRAGMA wal_autocheckpoint=0")
con.execute("CREATE TABLE message_nodes (row_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL, chat_message TEXT)")
earlier = int(os.environ["EARLIER"])
con.executemany("INSERT INTO message_nodes (session_id, chat_message) VALUES (?, ?)", [("z-earlier" if i < earlier else "a-last", r) for i, r in enumerate(sys.argv[2:])])
con.commit()
if os.environ["WAL"]:
    os._exit(0)
' "$db" "$@"
}
count() {
  rc=0
  : > "$work/summary.md"
  (cd "$repo" && RUNNER_TEMP="$work/rt" GITHUB_STEP_SUMMARY="$work/summary.md" bash -eo pipefail "$work/step.sh") > "$work/step.out" 2>&1 || rc=$?
}
# counted <n>: the step passed and both the log and the summary say Devin read n of the 5 files.
counted() {
  local line="devin-review: Devin read $1 of 5 tracked files"
  [ "$rc" = 0 ] && [ "$(cat "$work/step.out")" = "$line" ] && [ "$(cat "$work/summary.md")" = "$line" ]
}
# refused <error message>: the step failed with this one error.
refused() { [ "$rc" = 1 ] && [ "$(grep '::error::' "$work/step.out")" = "::error::$1" ]; }

two_calls=$(jq -nc '{role: "assistant", tool_calls: [
  {id: "t1", name: "read", arguments: {file_path: "/repo/a.txt"}},
  {id: "t2", name: "read", arguments: "{\"file_path\": \"/repo/b.txt\"}"}]}')
new_db "$two_calls" "$two_calls" "$(result t1 "$view")" "$(result t1 "$view")" "$(result t2 "$view")" \
  "$(read_of again /repo/a.txt)" "$(result again "$view")" \
  "$(read_of dot /repo/./a.txt)" "$(result dot "$view")" \
  "$(read_of denied /repo/c.txt)" "$(result denied "Read access to '/repo/c.txt' was denied")" \
  "$(read_of missing /repo/none.txt)" "$(result missing "File not found")" \
  "$(read_of outside /private/note.txt)" "$(result outside "$view")" \
  "$(read_of climbing /repo/../private/other.txt)" "$(result climbing "$view")" \
  "$(read_of unanswered /repo/d.txt)" \
  "$(call found find_file_by_name '{"file_path": "/repo/d.txt"}')" "$(result found "$view")" \
  "$(call broken read '"{"')" "$(result broken "$view")" \
  "$(call nopath read '{}')" "$(result nopath "$view")" \
  "$(read_of failed /repo/d.txt)" "$(result failed "File not found")" \
  "$(read_of thediff /pr/pr.diff)" "$(result thediff "$whole")" \
  "$(read_of last /repo/./e.txt)" "$(result last "$view")" \
  '{"role": "user", "content": "hello", "tool_calls": null}' \
  '{"role": "user", "tool_call_id": "unanswered", "content": "<file-view path=\"/repo/d.txt\">text"}' \
  '{"role": "tool", "tool_call_id": "unanswered", "content": null}' \
  "$(call nullpath read '{"file_path": null}')" "$(result nullpath "$view")"
count
check "files read: distinct answered reads of tracked files are counted, a, b and e" 'counted 3'
check "stats.json: holds the counts, the size of the diff and how the run went" \
  '[ "$(jq -cS . "$work/rt/devin-review/stats.json")" = "{\"attempts\":2,\"diff_added\":40,\"diff_files\":3,\"diff_removed\":7,\"files_read\":3,\"files_tracked\":5,\"seconds\":95,\"tokens_cached\":null,\"tokens_input\":null,\"tokens_output\":null}" ]'
# spent <request id as JSON> <metrics as JSON>: a reply with what the call to the model used.
spent() { jq -nc --argjson i "$1" --argjson m "$2" '{role: "assistant", content: "x", metadata: {request_id: $i, metrics: $m}}'; }
read_spent() { read_of d /pr/pr.diff | jq -c --argjson i "$1" --argjson m "$2" '.metadata = {request_id: $i, metrics: $m}'; }
tokens() { jq -c '[.tokens_input, .tokens_cached, .tokens_output]' "$work/rt/devin-review/stats.json"; }
first='{"input_tokens": 1000, "cache_read_tokens": 400, "output_tokens": 30}'
second='{"input_tokens": 200, "cache_read_tokens": 50, "output_tokens": 7}'
earlier=2 new_db "$(spent '"q1"' "$first")" "$(spent '"q1"' "$first")" "$(read_spent '"q2"' "$second")" "$(read_spent '"q2"' "$second")" "$(result d "$whole")"
count
check "tokens: each call once, though its reply is in two rows, over every attempt" '[ "$rc" = 0 ] && [ "$(tokens)" = "[1200,450,37]" ]'
new_db "$(spent '"q1"' "$second")" "$(read_spent '"q2"' "$second")" "$(result d "$whole")"
count
check "tokens: two calls that used the same are both counted" '[ "$(tokens)" = "[400,100,14]" ]'
for m in '"q2" null' '"q2" {"input_tokens":1,"output_tokens":2}' '"q2" {"input_tokens":1.5,"cache_read_tokens":0,"output_tokens":2}' '"q2" {"input_tokens":"1","cache_read_tokens":0,"output_tokens":2}' 'null {"input_tokens":1,"cache_read_tokens":0,"output_tokens":2}'; do
  new_db "$(spent '"q1"' "$first")" "$(read_spent "${m%% *}" "${m#* }")" "$(result d "$whole")"
  count
  check "tokens: one call without a count or an id ($m): none is given, and the run goes on" '[ "$rc" = 0 ] && [ "$(tokens)" = "[null,null,null]" ]'
done

wal=1 new_db "$(read_of w1 /repo/a.txt)" "$(result w1 "$view")" "$(read_of w2 /repo/b.txt)" "$(result w2 "$view")" "$(read_of w3 /pr/pr.diff)" "$(result w3 "$whole")"
check "a database whose rows are only in the -wal file: the fixture is one" '[ -s "$db-wal" ] && ! grep -qaF "message_nodes" "$db"'
count
check "a database whose rows are only in the -wal file: they are counted" 'counted 2'

new_db "$(read_of d ../pr/pr.diff)" "$(result d "$whole")" "$(read_of r c.txt)" "$(result r "$view")" null '{"role": "assistant", "tool_calls": [{"id": "x"}]}'
count
check "a relative path, a null row and a call without a name: the path is taken from /repo, the others are skipped" 'counted 1'

nothing="Devin did not read the diff; nothing is posted"
new_db "$(read_of d /pr/pr.diff)" "$(result d "$whole")"
count
check "only the diff read: passes, with 0 files counted" 'counted 0'
new_db "$(read_of p1 /pr/pr.diff)" "$(result p1 "$(diff_view 1 4 10)")" "$(read_of p3 /pr/pr.diff)" "$(result p3 "$(diff_view 8 10 10)")" \
  "$(read_of p2 /pr/pr.diff)" "$(result p2 "$(diff_view 4 8 10)")"
count
check "the diff read in three parts, out of order: passes" 'counted 0'
ran="1" new_db "$(read_of d /pr/pr.diff)" "$(result d "$whole")"
count
check "a number missing from what the run wrote: fails and writes no stats" '[ "$rc" != 0 ] && [ ! -e "$work/rt/devin-review/stats.json" ]'
new_db "$(read_of p1 /pr/pr.diff)" "$(result p1 "$(diff_view 1 4 10)")"
count
check "only the first part of the diff read: fails" 'refused "Devin read lines 1-4 of the diff'\''s 10 and not the rest; nothing is posted"'
new_db "$(read_of p1 /pr/pr.diff)" "$(result p1 "$(diff_view 1 4 10)")" "$(read_of p3 /pr/pr.diff)" "$(result p3 "$(diff_view 6 10 10)")"
count
check "the diff read with a gap at line 5: fails" 'refused "Devin read lines 1-4 of the diff'\''s 10 and not the rest; nothing is posted"'
new_db "$(read_of d /pr/pr.diff)" "$(result d "$view")"
count
check "a read of the diff that does not say its lines: fails" 'refused "Devin'\''s reads of the diff do not say which lines they returned; nothing is posted"'
new_db "$(read_of r /repo/a.txt)" "$(result r "$view")"
count
check "files read but not the diff: fails" 'refused "$nothing"'
earlier=2 new_db "$(read_of r /pr/pr.diff)" "$(result r "$whole")" '{"role": "assistant", "content": "[]"}'
count
check "the diff read only in an earlier attempt: fails" 'refused "$nothing"'
new_db "$(read_of denied /pr/pr.diff)" "$(result denied "Read access to '/pr/pr.diff' was denied")"
count
check "only a denied read: fails" 'refused "$nothing"'
check "only a denied read: the summary says 0 of 5" '[ "$(cat "$work/summary.md")" = "devin-review: Devin read 0 of 5 tracked files" ]'
check "only a denied read: no path from the database is printed" '! grep -q "pr\.diff" "$work/step.out"'
new_db
count
check "an empty table: fails" 'refused "$nothing"'

rm -rf "$work/rt"
count
check "no database: fails with its own message" 'refused "Devin'\''s session database does not exist; nothing is posted"'
check "no database: none is created and no count is reported" '[ ! -e "$db" ] && [ ! -s "$work/summary.md" ]'

new_db
rm "$db"; python3 -I -c 'import sqlite3, sys; sqlite3.connect(sys.argv[1]).execute("CREATE TABLE other (x)")' "$db"
count
check "no message_nodes table: fails with its own message" 'refused "Devin'\''s session database has no message_nodes table; nothing is posted"'

unreadable="Devin's session database could not be read; nothing is posted"
printf 'SECRET-TEXT not a database, long enough to be taken for a header of one' > "$db"
count
check "not a database: fails with its own message and prints nothing of it" 'refused "$unreadable" && ! grep -q "SECRET-TEXT\|Traceback" "$work/step.out"'
new_db 'SECRET-TEXT not JSON'
count
check "a row that is not JSON: fails with its own message and prints nothing of it" 'refused "$unreadable" && ! grep -q "SECRET-TEXT\|Traceback" "$work/step.out"'
new_db
python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("INSERT INTO message_nodes (session_id, chat_message) VALUES (\"last\", NULL)"); c.commit()' "$db"
count
check "a NULL row: fails as an unreadable database" 'refused "$unreadable"'

finish
