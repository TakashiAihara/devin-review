#!/usr/bin/env bash
# Runs the "Post the review" step of review.yml against a fake gh and checks what it would post.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract post "Post the review"

mkdir "$work/bin"
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
# Records each call with its argument boundaries, keeps what a POST sends and fails it with the
# HTTP status post_rc gives for that call, and answers a GET from the fixture for its endpoint
# through the caller's own --jq.
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/calls"
method=GET input= filter= args="$*"
while [ $# -gt 0 ]; do
  case "$1" in
    -X|--method) method=$2; shift 2 ;;
    --input) input=$2; shift 2 ;;
    --jq|-q) filter=$2; shift 2 ;;
    *) shift ;;
  esac
done
# gh sends nothing from stdin without --input -, so a write without it is refused as GitHub would.
case "$method" in POST|PATCH) [ "$input" = - ] || [ -f "$input" ] || { echo "gh: no body (HTTP 422)" >&2; exit 1; } ;; esac
# The status comment is kept apart from the reviews: created through the issue's comments,
# rewritten through the comment's own id.
case "$method $args" in
  "POST "*issues/7/comments*|"PATCH "*issues/comments/*)
    [ -z "${STATUS_FAIL:-}" ] || { echo "gh: refused (HTTP 403)" >&2; exit 1; }
    cat > "$FAKE/status.json"
    echo "$args" > "$FAKE/status_call"
    exit 0 ;;
esac
if [ "$method" = POST ]; then
  n=$(($(cat "$FAKE/posts") + 1)); echo "$n" > "$FAKE/posts"
  if [ -z "$input" ] || [ "$input" = - ]; then cat > "$FAKE/payload.$n.json"; else cp "$input" "$FAKE/payload.$n.json"; fi
  status=$(sed -n "${n}p" "$FAKE/post_rc")
  [ -z "$status" ] && exit 0
  echo "gh: refused (HTTP $status)" >&2
  exit 1
fi
case "$args" in
  "api graphql "*) [ -z "${THREADS_FAIL:-}" ] || { echo "gh: refused (HTTP 403)" >&2; exit 1; }; src="$FAKE/threads.json" ;;
  *pulls/7/reviews*) src="$FAKE/reviews.json" ;;
  *issues/7/comments*) src="$FAKE/issue_comments.json" ;;
  *) src="$FAKE/comments.json" ;;
esac
if [ -n "$filter" ]; then jq -r "$filter" "$src"; else cat "$src"; fi
EOF
chmod +x "$work/bin/gh"

# src/a.txt: line 2 is an added line that reads like a file header, lines 5-10 sit between the
# hunks, and the second hunk ends at line 13 after a removed line and a no-newline note.
# gone.txt has no line on the new side. The last file's header ends with the tab git adds for
# a path with a space.
in="$work/rt/devin-review"
mkdir -p "$in/pr"
cat > "$in/pr/pr.diff" <<'EOF'
diff --git a/src/a.txt b/src/a.txt
index 1111111..2222222 100644
--- a/src/a.txt
+++ b/src/a.txt
@@ -1,3 +1,4 @@
 one
+++ b/src/trap.txt
 two
 three
@@ -10,3 +11,3 @@
-old ten
 ten
+eleven
-twelve
\ No newline at end of file
+twelve
diff --git a/gone.txt b/gone.txt
deleted file mode 100644
--- a/gone.txt
+++ /dev/null
@@ -1,2 +0,0 @@
-x
-y
EOF
printf 'diff --git a/dir/my file.txt b/dir/my file.txt\nindex 1111111..2222222 100644\n--- a/dir/my file.txt\t\n+++ b/dir/my file.txt\t\n@@ -1 +1 @@\n-a\n+b\n' >> "$in/pr/pr.diff"

# run_step <findings.json, where severity and title may be left out> [review comments on the PR as
#          JSON] [reviews on the PR as JSON] [HTTP status each POST fails with, one per line; an
#          empty line succeeds] [comments on the PR's conversation as JSON]
run_step() {
  export FAKE="$work/fake"
  rm -rf "$FAKE"; mkdir "$FAKE"
  echo 0 > "$FAKE/posts"; : > "$FAKE/calls"
  jq -c 'map({severity: "low", title: "T"} + .)' <<< "$1" > "$in/findings.json"
  printf '%s' "${2:-[]}" > "$FAKE/comments.json"
  printf '%s' "${3:-[]}" > "$FAKE/reviews.json"
  printf '%s' "${4:-}" > "$FAKE/post_rc"
  printf '%s' "${5:-[]}" > "$FAKE/issue_comments.json"
  echo "${DROPPED:-0}" > "$in/dropped"
  printf '%s' "${STATS:-$stats}" > "$in/stats.json"
  jq -nc --argjson nodes "${THREADS:-[]}" '{data: {repository: {pullRequest: {reviewThreads: {nodes: $nodes}}}}}' > "$FAKE/threads.json"
  go
}
stats='{"attempts":2,"diff_added":40,"diff_files":3,"diff_removed":7,"files_read":12,"files_tracked":340,"seconds":95,"tokens_cached":1100200,"tokens_input":1234567,"tokens_output":890}'
go() {
  : > "$work/summary.md"
  rc=0
  PATH="$work/bin:$PATH" RUNNER_TEMP="$work/rt" GH_TOKEN=t REPO=o/r PR=7 HEAD_SHA=abc123def MODEL=prov/model-x \
    GITHUB_SERVER_URL=https://gh.example GITHUB_RUN_ID="${RUN:-900}" GITHUB_STEP_SUMMARY="$work/summary.md" bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
  posts=$(cat "$FAKE/posts")
}
# status_line <line>: the status comment has exactly this line.
status_line() { jq -r .body "$FAKE/status.json" | grep -qxF -- "$1"; }
payload() { jq -e "$2" "$FAKE/payload.$1.json" > /dev/null; }
# body_line <n> <line>: the n-th posted review's body has exactly this line.
body_line() { jq -r .body "$FAKE/payload.$1.json" | grep -qxF -- "$2"; }

# keys_review <keys JSON> <marker>: a review by the workflow that carries only the keys line.
keys_review() { jq -nc --argjson k "$1" --arg m "$2" '{user: {login: "github-actions[bot]"}, body: ("x\n\n<!-- devin-review-keys " + ($k | tojson) + " -->\n" + $m)}'; }
bot='"user":{"login":"github-actions[bot]"}'
mine='<!-- devin-review prov/model-x -->'
item7='- `src/a.txt:7` **[low] T**'
item13='- `src/a.txt:13` **[low] T**'
comments='[{'"$bot"',"path":"src/a.txt","line":2,"body":"old '$mine'"},
  {'"$bot"',"path":"src/a.txt","line":13,"body":"from another model <!-- devin-review other/model -->"},
  {"user":{"login":"someone"},"path":"src/a.txt","line":13,"body":"copied marker '$mine'"},
  {'"$bot"',"path":"src/a.txt","line":4,"body":"outdated '$mine'","position":null},
  {'"$bot"',"path":"src/a.txt","line":null,"body":"outdated '$mine'"}]'

run_step '[
  {"path": "src/a.txt", "line": 13, "body": "B13 body"},
  {"path": "src/a.txt", "line": 7, "body": "B-seven body"},
  {"path": "src/a.txt", "line": 14, "body": "B14 body"},
  {"path": "gone.txt", "line": 1, "body": "BGONE body"},
  {"path": "src/a.txt", "line": 2, "body": "B2 body"}
]' "$comments"
check "findings: exits 0" '[ "$rc" = 0 ]'
check "findings: one review posted" '[ "$posts" = 1 ]'
check "findings: existing comments are read from the PR" 'grep -q "repos/o/r/pulls/7/comments" "$FAKE/calls"'
check "findings: both lists are read through every page" \
  '[ "$(grep -c "^api'$'\t''--paginate'$'\t''repos/o/r/pulls/7/\(comments\|reviews\)?per_page=100'$'\t''--jq" "$FAKE/calls")" = 2 ]'
check "findings: the review is posted to the PR" 'grep -q "POST'$'\t''repos/o/r/pulls/7/reviews'$'\t''" "$FAKE/calls"'
check "findings: review is a comment on the event head" 'payload 1 ".commit_id == \"abc123def\" and .event == \"COMMENT\""'
check "findings: the one line in the diff becomes the one inline comment" \
  'payload 1 "(.comments | length) == 1 and .comments[0].path == \"src/a.txt\" and .comments[0].line == 13 and .comments[0].side == \"RIGHT\""'
check "findings: the inline comment carries the finding and the marker" \
  'payload 1 ".comments[0].body | contains(\"B13 body\") and contains(\"<!-- devin-review prov/model-x -->\")"'
check "findings: the review body carries the marker" 'payload 1 ".body | contains(\"<!-- devin-review prov/model-x -->\")"'
check "findings: a line between hunks goes to the review body with its place" 'body_line 1 "$item7"'
check "findings: a deleted file goes to the review body" 'payload 1 ".body | contains(\"BGONE body\")"'
check "findings: a removed line and a no-newline note do not move the numbering" 'payload 1 ".body | contains(\"B14 body\")"'
check "findings: the review body starts with the reviewer and the model" 'payload 1 ".body | startswith(\"**Devin** \`prov/model-x\` review\n\")"'
check "findings: the inline comment starts with the reviewer and the model" 'payload 1 ".comments[0].body | startswith(\"**Devin** \`prov/model-x\`\n\n**[low] T**\n\n\")"'
check "findings: an item listed in the body does not repeat the reviewer" '[ "$(jq -r .body "$FAKE/payload.1.json" | grep -cF "**Devin**")" = 1 ]'
check "findings: a line this reviewer already commented on is dropped" '! grep -q "B2 body" "$FAKE/payload.1.json"'
check "findings: the summary has the head, the model and the counts" \
  'grep -qx "abc123d prov/model-x inline comments: 1 / outside the diff: 3 / already reported: 1" "$work/summary.md"'
check "findings: with no status comment yet, one is created on the PR" 'grep -q "POST.*repos/o/r/issues/7/comments" "$FAKE/status_call"'
check "findings: the status comment starts with the reviewer, the commit and the result, and ends with its marker" \
  'jq -e ".body | startswith(\"**Devin** \`prov/model-x\` review (abc123d): inline comments: 1 / outside the diff: 3 / already reported: 1\n\") and endswith(\"\n<!-- devin-review-status prov/model-x -->\")" "$FAKE/status.json" > /dev/null'
check "findings: the status comment counts every finding by severity" 'status_line "| Count | 0 | 0 | 5 |"'
check "findings: the status comment shows the size of the diff, the files read, the time and the retries" \
  'status_line "| Diff | files: 3, lines: +40 / -7 |" && status_line "| Files Devin read | 12 / 340 |" && status_line "| Devin run time | 1 min 35 s |" && status_line "| Retries | 1 |"'
check "findings: the status comment shows the tokens, with commas" 'status_line "| Tokens | input 1,234,567 (plus 1,100,200 cached), output 890 |"'
check "findings: the status comment links the run" 'status_line "| Log | [run 900](https://gh.example/o/r/actions/runs/900) |"'
check "findings: the first run is the only row of the history" \
  'status_line "| abc123d | 0 | 0 | 5 | 1 min 35 s | [run](https://gh.example/o/r/actions/runs/900) |" && status_line "<!-- devin-review-history [[\"abc123d\",0,0,5,95,\"900\"]] -->"'
posted_body=$(jq '.body' "$FAKE/payload.1.json")
posted_comment=$(jq '.comments[0].body' "$FAKE/payload.1.json")

off_diff='[
  {"path": "src/a.txt", "line": 7, "body": "B-seven body"},
  {"path": "src/a.txt", "line": 14, "body": "B14 body"},
  {"path": "gone.txt", "line": 1, "body": "BGONE body"}
]'
run_step "$off_diff" '[]' '[{'"$bot"',"body":'"$posted_body"'}, {'"$bot"',"body":null}]'
check "next push: findings the last review listed in its body are not posted again" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'

run_step "$off_diff" '[]' '[{'"$bot"',"body":'"$(jq 'gsub("\n"; "\r\n")' <<< "$posted_body")"'}]'
check "next push, body stored with CRLF: the listed findings are still not posted again" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'

run_step "$off_diff" '[]' '[{"user":{"login":"someone"},"body":'"$posted_body"'}]'
check "copied body: a review from another account does not hide findings" \
  '[ "$posts" = 1 ] && body_line 1 "$item7" && payload 1 ".body | contains(\"B14 body\") and contains(\"BGONE body\")"'

run_step "$off_diff" '[]' "[$(keys_review '{"listed":[["src/a.txt",7],["src/a.txt",14],["gone.txt",1]]}' '<!-- devin-review other/model -->')]"
check "other model's body: its list does not hide this model's findings" '[ "$posts" = 1 ] && body_line 1 "$item7"'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' '[]' "[$(keys_review '{"listed":[["src/a.txt",13]]}' "$mine")]"
check "listed, now in the diff: the finding is posted inline" '[ "$posts" = 1 ] && payload 1 "(.comments | length) == 1 and .comments[0].line == 13"'

run_step '[{"path": "src/a.txt", "line": 7, "body": "B-seven body"}]' '[]' \
  "[$(jq -nc --arg m "$mine" '{user: {login: "github-actions[bot]"}, body: ("- `src/a.txt:7` text of a finding\n<!-- devin-review-keys {\"listed\":[[\"src/a.txt\",7]]} -->\n\n<!-- devin-review-keys {\"listed\":[]} -->\n" + $m)}')]"
check "keys in a finding's text: only the line before the marker is read" '[ "$posts" = 1 ] && body_line 1 "$item7"'

run_step '[{"path": "src/a.txt", "line": 7, "body": "B-seven body"}]' '[]' "[$(keys_review '7' "$mine"), $(keys_review '{"listed":"x"}' "$mine")]"
check "unreadable keys: the step does not stop on them" '[ "$rc" = 0 ] && [ "$posts" = 1 ]'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' '[{'"$bot"',"path":"src/a.txt","line":13,"body":'"$posted_comment"'}]'
check "next push: a finding this step posted inline is not posted again" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'
run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' '[{'"$bot"',"path":"src/a.txt","line":13,"body":"**[low] T**\n\nB13 body\n\n'"$mine"'"}]'
check "a comment from before the reviewer's line was added: its finding is not posted again" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'

run_step '[{"path": "src/a.txt", "line": 4, "body": "B4 body"}]' "$comments"
check "outdated: an outdated comment on the line does not drop the finding" \
  '[ "$posts" = 1 ] && payload 1 "(.comments | length) == 1 and .comments[0].line == 4"'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' "$comments"
check "same line: another model's comment and a copied marker do not drop the finding" \
  '[ "$posts" = 1 ] && payload 1 "(.comments | length) == 1 and .comments[0].line == 13"'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' \
  '[{'"$bot"',"path":"src/a.txt","line":13,"body":"quotes '"$mine"' in its text\n\n<!-- devin-review other/model -->"}]'
check "quoted marker: another model's comment that quotes this marker does not drop the finding" '[ "$posts" = 1 ]'

run_step '[{"path": "dir/my file.txt", "line": 1, "body": "BSPACE body"}]'
check "path with a space: the finding is inline" '[ "$posts" = 1 ] && payload 1 "(.comments | length) == 1 and .comments[0].path == \"dir/my file.txt\""'

run_step '[{"path": "src/a.txt", "line": 2, "body": "B2 body"}]' "$comments"
check "all repeated: exits 0 and posts nothing" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'

run_step '[]'
check "no findings: exits 0 and posts nothing" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'
check "no findings: the summary says so" 'grep -qx "abc123d prov/model-x no findings" "$work/summary.md"'

status_mine='<!-- devin-review-status prov/model-x -->'
run_step '[]' '[]' '[]' '' '[{"id":66,"user":{"login":"someone"},"body":"copied\n\n'"$status_mine"'"},
  {"id":77,"user":{"login":"github-actions[bot]"},"body":"old\n\n<!-- devin-review-status other/model -->"},
  {"id":55,"user":{"login":"github-actions[bot]"},"body":"old\n\n'"$status_mine"'"},
  {"id":88,"user":{"login":"github-actions[bot]"},"body":null}]'
check "status exists: this model's own comment is rewritten, not another account's or another model's" \
  'grep -q "PATCH.*repos/o/r/issues/comments/55" "$FAKE/status_call" && jq -e ".body | startswith(\"**Devin** \`prov/model-x\` review (abc123d): no findings\n\")" "$FAKE/status.json" > /dev/null'
check "status exists, from before the history was kept: the history starts with this run" 'status_line "<!-- devin-review-history [[\"abc123d\",0,0,0,95,\"900\"]] -->"'
check "status exists: the conversation is read through every page" 'grep -q "^api'$'\t''--paginate'$'\t''repos/o/r/issues/7/comments?per_page=100'$'\t''" "$FAKE/calls"'

# status_with <line before the marker>: this model's own status comment with that line.
status_with() { jq -nc --arg l "$1" --arg m "$status_mine" '[{id: 55, user: {login: "github-actions[bot]"}, body: ("old\n\n" + $l + "\n" + $m)}]'; }
RUN=901 run_step '[]' '[]' '[]' '' "$(status_with '<!-- devin-review-history [["1111111",1,2,3,60,"800"]] -->')"
check "a second push: the new run goes above the earlier one in the table and after it in the kept entries" \
  '[ "$(jq -r .body "$FAKE/status.json" | grep -A1 "^| abc123d |" | tail -n 1)" = "| 1111111 | 1 | 2 | 3 | 1 min 0 s | [run](https://gh.example/o/r/actions/runs/800) |" ] && status_line "<!-- devin-review-history [[\"1111111\",1,2,3,60,\"800\"],[\"abc123d\",0,0,0,95,\"901\"]] -->"'
old_ja='**Devin** `prov/model-x` のレビュー (1111111): 指摘なし\n\n| 今回の指摘 | high | medium | low |\n\n</details>\n\n<!-- devin-review-history [["1111111",1,2,3,60,"800"]] -->\n'
RUN=901 run_step '[]' '[]' '[]' '' "$(jq -nc --arg b "$(printf "$old_ja")" --arg m "$status_mine" '[{id: 55, user: {login: "github-actions[bot]"}, body: ($b + "\n" + $m)}]')"
check "a status comment written in Japanese by the earlier version: rewritten in place in English, with its history" \
  'grep -q "PATCH.*repos/o/r/issues/comments/55" "$FAKE/status_call" && ! LC_ALL=C grep -q "[^ -~]" <(jq -r .body "$FAKE/status.json") && status_line "<!-- devin-review-history [[\"1111111\",1,2,3,60,\"800\"],[\"abc123d\",0,0,0,95,\"901\"]] -->"'
RUN=800 run_step '[]' '[]' '[]' '' "$(status_with '<!-- devin-review-history [["1111111",1,2,3,60,"800"]] -->')"
check "the same run again: its entry is replaced" 'status_line "<!-- devin-review-history [[\"abc123d\",0,0,0,95,\"800\"]] -->"'
RUN=901 run_step '[]' '[]' '[]' '' "$(status_with '<!-- devin-review-history [["[x](y)",1,2,3,60,"800"],["1111111","1",2,3,60,"800"],["1111111",1,2,3,60,"8/../x"],["1111111",1,2,3],7,["2222222",0,0,1,5,"801"]] -->')"
check "entries of another shape: only the good one is taken back" 'status_line "<!-- devin-review-history [[\"2222222\",0,0,1,5,\"801\"],[\"abc123d\",0,0,0,95,\"901\"]] -->"'
RUN=901 run_step '[]' '[]' '[]' '' "$(status_with "<!-- devin-review-history $(jq -nc '[range(30) | ["1111111", 0, 0, ., 5, "8\(. + 100)"]]') -->")"
check "a long history: the newest 20 are kept" '[ "$(jq -r .body "$FAKE/status.json" | sed -n "s/^<!-- devin-review-history \(.*\) -->$/\1/p" | jq -c "[length, .[0][3], .[19][5]]")" = "[20,11,\"901\"]" ]'
RUN=901 run_step '[]' '[]' '[]' '' "$(status_with '<!-- devin-review-history not json -->')"
check "a history that is not JSON: starts over" '[ "$rc" = 0 ] && status_line "<!-- devin-review-history [[\"abc123d\",0,0,0,95,\"901\"]] -->"'

for other in '{}' '5' '"x"' 'null'; do
  RUN=901 run_step '[]' '[]' '[]' '' "$(status_with "<!-- devin-review-history $other -->")"
  check "a history that is JSON but not a list ($other): starts over" '[ "$rc" = 0 ] && status_line "<!-- devin-review-history [[\"abc123d\",0,0,0,95,\"901\"]] -->"'
done

thread() { jq -nc --argjson r "$1" --arg u "$2" --arg b "$3" '{isResolved: $r, comments: {nodes: [{body: $b, author: {login: $u}}]}}'; }
THREADS="[$(thread false github-actions "a $mine"),$(thread false github-actions "b $mine"),$(thread true github-actions "c $mine"),$(thread false github-actions "d <!-- devin-review other/model -->"),$(thread false someone "e $mine"),{\"isResolved\":false,\"comments\":{\"nodes\":[{\"body\":\"f\",\"author\":null}]}}]" run_step '[]'
check "open threads: only this model's own comments that nobody resolved are counted" 'status_line "Unresolved inline comments: 2 (when this comment was written)"'
check "open threads: every page is read" 'grep -q "^api'$'\t''graphql'$'\t''--paginate'$'\t''" "$FAKE/calls"'
check "open threads: the owner and the name are sent as text, so that a name of digits stays one" 'grep -q "'$'\t''-f'$'\t''owner=o'$'\t''-f'$'\t''name=r'$'\t''-F'$'\t''number=7" "$FAKE/calls"'
run_step '[]'
check "no thread: the number is 0" 'status_line "Unresolved inline comments: 0 (when this comment was written)"'
THREADS_FAIL=1 run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]'
check "open threads cannot be read: a warning, and the status comment is written without the number" \
  '[ "$rc" = 0 ] && grep -q "^::warning::The open review threads" "$work/step.out" && [ -e "$FAKE/status.json" ] && ! grep -q "Unresolved" "$FAKE/status.json"'

for bad in '{}' '[1]' 'x' "$(jq -c '.seconds = "9 [x](y)"' <<< "$stats")" "$(jq -c '.seconds = -1' <<< "$stats")" "$(jq -c '.attempts = 1.5' <<< "$stats")" "$(jq -c '.more = 1' <<< "$stats")" "$(jq -c '.seconds = 1e12' <<< "$stats")" \
  "$(jq -c '.tokens_input = null' <<< "$stats")" "$(jq -c '.seconds = null' <<< "$stats")" "$(jq -c '.tokens_output = "1"' <<< "$stats")"; do
  STATS=$bad run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]'
  check "stats that are not the numbers expected ($bad): fails before anything is posted" '[ "$rc" = 1 ] && grep -q "^::error::the stats in the artifact" "$work/step.out" && [ "$posts" = 0 ] && [ ! -e "$FAKE/status.json" ]'
done
STATS=$(jq -c '.seconds = 59 | .attempts = 1' <<< "$stats") run_step '[]'
check "under a minute and no retry: shown in seconds, with 0 retries" 'status_line "| Devin run time | 59 s |" && status_line "| Retries | 0 |"'
STATS=$(jq -c '.tokens_cached = null | .tokens_input = null | .tokens_output = null' <<< "$stats") run_step '[]'
check "no token counts: the row is left out" '[ "$rc" = 0 ] && ! grep -q "| Tokens |" "$FAKE/status.json" && status_line "| Retries | 1 |"'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' '[]' '[]' $'422\n'
check "refused inline: exits 0 after a second post" '[ "$rc" = 0 ] && [ "$posts" = 2 ]'
check "refused inline: the refusal is in the log" 'grep -q "HTTP 422" "$work/step.out"'
refused_body=$(jq '.body' "$FAKE/payload.2.json")
check "refused inline: the summary says the findings went to the body" 'grep -qx "abc123d prov/model-x GitHub refused the inline comments / listed in the review body: 1" "$work/summary.md"'
check "refused inline: the second post is a comment on the head with the finding in the body and no inline comment" \
  'payload 2 ".commit_id == \"abc123def\" and .event == \"COMMENT\" and ((.comments // []) | length) == 0" && body_line 2 "$item13"'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' '[]' '[{'"$bot"',"body":'"$refused_body"'}]'
check "next push after a refusal: the refused finding is not tried or posted again" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'

mixed='[{"path": "src/a.txt", "line": 13, "body": "B13 body"}, {"path": "src/a.txt", "line": 7, "body": "B-seven body"}]'
run_step "$mixed" '[]' '[]' $'422\n'
check "refused, mixed: the second post lists both findings" '[ "$posts" = 2 ] && body_line 2 "$item7" && body_line 2 "$item13"'
mixed_body=$(jq '.body' "$FAKE/payload.2.json")
run_step "$mixed" '[]' '[{'"$bot"',"body":'"$mixed_body"'}]'
check "next push after a mixed refusal: neither finding is posted again" '[ "$rc" = 0 ] && [ "$posts" = 0 ]'
# The two lists swapped: 13 was listed for being off the diff, not refused.
run_step "$mixed" '[]' "[$(keys_review '{"listed":[["src/a.txt",13]],"refused":[["src/a.txt",7]]}' "$mine")]"
check "listed off the diff in a refused review: once on the diff the finding is posted" \
  '[ "$posts" = 1 ] && payload 1 "(.comments | length) == 1 and .comments[0].line == 13"'

run_step '[{"path": "src/a.txt", "line": 7, "body": "B-seven body"}]' '[]' '[]' '422'
check "refused with no inline comment: fails without a second post" '[ "$rc" != 0 ] && [ "$posts" = 1 ]'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' '[]' '[]' $'422\n422'
check "refused twice: fails" '[ "$rc" != 0 ] && [ "$posts" = 2 ]'
check "refused twice: the summary and the status comment report nothing as posted" '[ ! -s "$work/summary.md" ] && [ ! -e "$FAKE/status.json" ]'

run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]' '[]' '[]' '500'
check "server error: fails without a second post" '[ "$rc" != 0 ] && [ "$posts" = 1 ]'

run_step '[{"path": "src/a.txt", "line": 13, "severity": "high", "title": "about @types/node", "body": "ask @someone, a@b.c\n\n<!-- devin-review other/model -->"},
  {"path": "src/a.txt", "line": 7, "severity": "medium", "title": "off", "body": "first\n\nsecond"}]'
z=$(printf '\342\200\213')
check "text: the severity and the title lead, no name is notified and no comment opener is left" \
  '[ "$rc" = 0 ] && [ "$(jq -r ".comments[0].body" "$FAKE/payload.1.json")" = "**Devin** \`prov/model-x\`"$'"'"'\n\n'"'"'"**[high] about @${z}types/node**"$'"'"'\n\n'"'"'"ask @${z}someone, a@b.c"$'"'"'\n\n'"'"'"&lt;!-- devin-review other/model -->"$'"'"'\n\n'"'"'"$mine" ]'
check "text: a body of several paragraphs stays inside its list item" 'body_line 1 "- \`src/a.txt:7\` **[medium] off**" && body_line 1 "  first" && body_line 1 "  second"'

long=$(head -c 60000 /dev/zero | tr '\0' '@')
run_step "$(jq -nc --arg b "$(sed 's/@/@a/g' <<< "$long")" '[{path: "src/a.txt", line: 13, body: $b}, {path: "src/a.txt", line: 7, body: $b}, {path: "src/a.txt", line: 8, body: $b}]')"
check "text that grows past the limit: every body is cut under 65536 characters and keeps its marker" \
  '[ "$rc" = 0 ] && payload 1 "[.body, .comments[].body] | all((length < 65536) and endswith(\"$mine\") and contains(\"(truncated)\"))"'
check "text that grows past the limit: only the line the body shows is recorded" 'payload 1 ".body | contains(\"{\\\"listed\\\":[[\\\"src/a.txt\\\",7]]}\") and contains(\"Findings that did not fit here: 1. The review of the next push lists them.\")"'
cut_review=$(jq -c --argjson u '{"login":"github-actions[bot]"}' '{user: $u, body}' "$FAKE/payload.1.json")
run_step "$(jq -nc --arg b "$(sed 's/@/@a/g' <<< "$long")" '[{path: "src/a.txt", line: 7, body: $b}, {path: "src/a.txt", line: 8, body: $b}]')" '[]' "[$cut_review]"
check "next push after a cut body: the finding left out is posted, the one shown is not" \
  '[ "$rc" = 0 ] && [ "$posts" = 1 ] && payload 1 ".body | contains(\"src/a.txt:8\") and (contains(\"src/a.txt:7\") | not) and contains(\"{\\\"listed\\\":[[\\\"src/a.txt\\\",8]]}\")"'

many=$(jq -nc '[range(1; 2001) | {path: "src/a.txt", line: (1000 + .), body: "short"}]')
run_step "$many"
check "many short findings: the body with its keys stays under 65536 characters" \
  '[ "$rc" = 0 ] && payload 1 "(.body | length) < 65536 and (.body | contains(\"The review of the next push lists them.\"))"'

# all_shown <n>: every line the n-th posted body records as said has its place in the text above the keys.
all_shown() {
  payload "$1" '(.body | split("\n<!-- devin-review-keys ")[0]) as $text
    | (.body | capture("devin-review-keys (?<k>.*) -->").k | fromjson) as $k
    | [($k.listed // [])[], ($k.refused // [])[]] | all(("`" + .[0] + ":" + (.[1] | tostring) + "`") as $p | $text | contains($p))'
}
# Two findings that fit a budget of 60000 counted without the title and the heading, while the
# text with them runs 2 characters past the cut: the second would be recorded but cut. The
# first item is 59929 characters (31 of list prefix and title, then the text).
near=$(head -c 59898 /dev/zero | tr '\0' 'x')
run_step "$(jq -nc --arg b "$near" '[{path: "src/a.txt", line: 7, body: $b}, {path: "src/a.txt", line: 8, body: "short"}]')"
check "a first finding near the limit: the one after it is left for the next push, not recorded" \
  '[ "$rc" = 0 ] && all_shown 1 && payload 1 ".body | contains(\"{\\\"listed\\\":[[\\\"src/a.txt\\\",7]]}\")"'
check "a first finding near the limit: the status counts the one left for the next push" \
  'grep -qx "abc123d prov/model-x inline comments: 0 / outside the diff: 1 / already reported: 0 / no room, left for the next review: 1" "$work/summary.md"'
check "many short findings: every line recorded is shown" 'run_step "$many" && all_shown 1'

run_step "$(jq -nc --arg b "$near" '[{path: "src/a.txt", line: 7, body: $b}, {path: "src/a.txt", line: 7, body: $b}]')"
check "two findings on one line, one left out: the line is not recorded" '[ "$rc" = 0 ] && payload 1 ".body | contains(\"{\\\"listed\\\":[]}\")"'

run_step "$(jq -nc --arg b "$near" '[{path: "src/a.txt", line: 13, body: $b}, {path: "src/a.txt", line: 12, body: $b}]')" '[]' '[]' '422'
check "refused, with more than one body can hold: only the finding shown is recorded as refused" \
  '[ "$rc" = 0 ] && [ "$posts" = 2 ] && all_shown 2 && payload 2 ".body | contains(\"{\\\"listed\\\":[],\\\"refused\\\":[[\\\"src/a.txt\\\",13]]}\")"'
check "refused, with more than one body can hold: the status counts what the body shows" \
  'grep -qx "abc123d prov/model-x GitHub refused the inline comments / listed in the review body: 1 / no room, left for the next review: 1" "$work/summary.md"'

DROPPED=2 run_step '[]'
check "every finding dropped for its path: the status does not say no findings, and no review is posted" \
  '[ "$rc" = 0 ] && [ "$posts" = 0 ] && [ "$(jq -r .body "$FAKE/status.json" | head -n 1)" = "**Devin** \`prov/model-x\` review (abc123d): inline comments: 0 / outside the diff: 0 / already reported: 0 / dropped, path not in the head: 2" ]'
DROPPED=x run_step '[]'
check "a dropped count that is not a number: fails" '[ "$rc" = 1 ] && grep -q "^::error::the dropped count" "$work/step.out"'

run_step '[{"path": "src/a.txt", "line": 13, "title": "ask &#64;one", "body": "and &#x40;two, &#064;three, &commat;four"}]'
check "text: @ written as an entity notifies no one either" \
  '[ "$rc" = 0 ] && [ "$(jq -r ".comments[0].body | split(\"\n\n\")[1:3] | join(\" \")" "$FAKE/payload.1.json")" = "**[low] ask @${z}one** and @${z}two, @${z}three, @${z}four" ]'

STATUS_FAIL=1 run_step '[{"path": "src/a.txt", "line": 13, "body": "B13 body"}]'
check "the status comment cannot be written: the job fails after the review is posted" '[ "$rc" != 0 ] && [ "$posts" = 1 ]'

rm "$in/pr/pr.diff"
go
check "no diff in the artifact: fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out"'

finish
