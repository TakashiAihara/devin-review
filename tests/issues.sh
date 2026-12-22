#!/usr/bin/env bash
# Runs the "File the issues" step of review.yml against a fake gh and checks what it would file.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract issues "File the issues"

mkdir "$work/bin"
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
# Records each call with its argument boundaries. Answers a label list from the fixture, a
# paginated issues list through the caller's own --jq, and keeps what an issue create is given.
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/calls"
filter= title= body_file=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    --jq) filter=${args[i + 1]} ;;
    --title) title=${args[i + 1]} ;;
    --body-file) body_file=${args[i + 1]} ;;
  esac
done
case "$1 $2" in
  "label list")
    [ ! -e "$FAKE/label_list_fails" ] || { echo "gh: label list refused" >&2; exit 1; }
    # After a refused create, the list shows what the other run created.
    if [ -e "$FAKE/label_create_fails" ] && grep -q "^label"$'\t'"create"$'\t' "$FAKE/calls"; then cat "$FAKE/labels_after"; else cat "$FAKE/labels"; fi ;;
  "label create")
    [ ! -e "$FAKE/label_create_fails" ] || { echo "gh: label already exists" >&2; exit 1; } ;;
  "api --paginate")
    [ ! -e "$FAKE/issue_list_fails" ] || { echo "gh: HTTP 502" >&2; exit 1; }
    jq -r "$filter" "$FAKE/issues.json" ;;
  "issue create")
    # A real gh may read stdin; the step has to keep the rest of its findings out of reach.
    cat > /dev/null
    n=$(($(cat "$FAKE/creates") + 1)); echo "$n" > "$FAKE/creates"
    cp "$body_file" "$FAKE/body.$n"; printf '%s' "$title" > "$FAKE/title.$n"
    [ -z "$(sed -n "${n}p" "$FAKE/create_rc")" ] || { echo "gh: HTTP 422" >&2; exit 1; }
    echo "https://github.com/o/r/issues/$n" ;;
  *) echo "fake gh: unexpected call: $*" >&2; exit 99 ;;
esac
EOF
chmod +x "$work/bin/gh"

# finding <path> <line> <severity> <title> <body>
finding() { jq -nc --arg p "$1" --argjson l "$2" --arg s "$3" --arg t "$4" --arg b "$5" '{path: $p, line: $l, severity: $s, title: $t, body: $b}'; }
# list <finding>...: a JSON array
list() { printf '%s\n' "$@" | jq -sc .; }

# run_step <findings JSON array>; the fixtures are the variables labels, issues, create_rc and
# max below, and the files issue_list_fails / label_list_fails in $FAKE when set.
labels=devin-review
labels_after=devin-review
server=https://github.com
issues='[]'
create_rc=
max=10
run_step() {
  export FAKE="$work/fake"
  rm -rf "$FAKE" "$work/rt"; mkdir -p "$FAKE" "$work/rt/findings"
  echo 0 > "$FAKE/creates"; : > "$FAKE/calls"
  printf '%s\n' "$labels" > "$FAKE/labels"
  printf '%s' "$issues" > "$FAKE/issues.json"
  printf '%s' "$create_rc" > "$FAKE/create_rc"
  [ -z "${list_fails:-}" ] || : > "$FAKE/issue_list_fails"
  [ -z "${label_fails:-}" ] || : > "$FAKE/label_list_fails"
  [ -z "${label_create_fails:-}" ] || { : > "$FAKE/label_create_fails"; printf '%s\n' "$labels_after" > "$FAKE/labels_after"; }
  printf '%s' "$1" > "$work/rt/findings/findings.json"
  : > "$work/summary.md"
  rc=0
  PATH="$work/bin:$PATH" RUNNER_TEMP="$work/rt" GH_TOKEN=t MAX_ISSUES="$max" MODEL=swe-2-1-max REPO=o/r SHA=abc123 SERVER_URL="$server" \
    RUN_URL=https://github.com/o/r/actions/runs/9 GITHUB_STEP_SUMMARY="$work/summary.md" \
    bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
  creates=$(cat "$FAKE/creates")
}
# title_n <n>: the title the n-th issue was created with.
title_n() { cat "$FAKE/title.$1"; }
tab=$'\t'

fp_a=5e22588d5106a694
fp_b=2f5eda548ebed7ec
fp_c=4893cb8967a72a60
A=$(finding src/a.txt 3 high "Title A" "Body A")
B=$(finding src/b.txt 7 low "Title B" "Body B")
C=$(finding src/c.txt 9 medium "Title C" "Body C")
D=$(finding src/d.txt 2 high "Title D" "Body D")

run_step "$(list "$A")"
printf '%s\n' \
  'Body A' \
  '' \
  '- 場所: [src/a.txt:3](https://github.com/o/r/blob/abc123/src/a.txt#L3)' \
  '- 重要度: high' \
  '- モデル: swe-2-1-max' \
  '- 実行: https://github.com/o/r/actions/runs/9' \
  '' \
  '<!-- devin-review:fingerprint=5e22588d5106a694 -->' > "$work/expected.body"
check "a new finding: exits 0 and files one issue" '[ "$rc" = 0 ] && [ "$creates" = 1 ]'
check "a new finding: the body is exactly the specified text" 'cmp -s "$FAKE/body.1" "$work/expected.body"'
check "a new finding: the issue is created with its title and the label" \
  'grep -qF "issue${tab}create${tab}-R${tab}o/r${tab}--title${tab}Title A${tab}--label${tab}devin-review${tab}--body-file${tab}" "$FAKE/calls"'
check "a new finding: existing issues are listed through every page, open and closed, by label" \
  'grep -qF "api${tab}--paginate${tab}repos/o/r/issues?state=all&labels=devin-review&per_page=100${tab}--jq${tab}" "$FAKE/calls"'
check "a new finding: the summary says what happened" \
  'grep -qx "devin-review: 1 findings, 1 filed, 0 skipped as already filed, 0 left over because of the limit of 10, 0 failed" "$work/summary.md" && grep -qx "devin-review: 1 findings, 1 filed, 0 skipped as already filed, 0 left over because of the limit of 10, 0 failed" "$work/step.out"'

run_step "$(list "$(finding "docs/my file.md" 4 low "Title E" "Body E")")"
check "a path with a space: the link is percent-encoded" \
  'grep -qxF -- "- 場所: [docs/my file.md:4](https://github.com/o/r/blob/abc123/docs/my%20file.md#L4)" "$FAKE/body.1" && grep -qxF "<!-- devin-review:fingerprint=0d4d647d0abff182 -->" "$FAKE/body.1"'

run_step "$(list "$A")"
check "label exists: it is not created" '! grep -q "^label${tab}create${tab}" "$FAKE/calls"'
check "label exists: it is looked up in the repository" \
  'grep -qx "label${tab}list${tab}-R${tab}o/r${tab}--search${tab}devin-review${tab}--limit${tab}1000${tab}--json${tab}name${tab}--jq${tab}.\[\].name${tab}" "$FAKE/calls"'

labels=Devin-Review
run_step "$(list "$A")"
check "a label that differs only in case exists: it is not created" '[ "$rc" = 0 ] && [ "$creates" = 1 ] && ! grep -q "^label${tab}create${tab}" "$FAKE/calls"'
labels=devin-review

labels=$'bug\ndevin-review-old'
run_step "$(list "$A")"
check "only a similar label exists: the label is created, with a description" \
  '[ "$rc" = 0 ] && grep -qF "label${tab}create${tab}devin-review${tab}-R${tab}o/r${tab}--description${tab}Findings from the devin-review workflow${tab}" "$FAKE/calls"'

labels=
run_step "$(list "$A")"
check "no label exists: it is created once and the issue is still filed" \
  '[ "$(grep -c "^label${tab}create${tab}" "$FAKE/calls")" = 1 ] && [ "$creates" = 1 ]'
labels=

# Another model's run creates the label between this run's list and its create.
label_create_fails=1
run_step "$(list "$A")"
check "the label is created by another run meanwhile: the refused create is accepted and the issue is filed" \
  '[ "$rc" = 0 ] && [ "$creates" = 1 ] && grep -q "^label${tab}create${tab}" "$FAKE/calls"'
unset label_create_fails

# The create is refused and the label is still not there: it is not another run's, so stop.
label_create_fails=1
labels_after=bug
run_step "$(list "$A")"
check "the label create fails and the label still does not exist: the step fails and files nothing" '[ "$rc" != 0 ] && [ "$creates" = 0 ]'
unset label_create_fails
labels_after=devin-review

labels_after=Devin-Review
label_create_fails=1
run_step "$(list "$A")"
check "the label create is refused and the label now exists in another case: accepted" '[ "$rc" = 0 ] && [ "$creates" = 1 ]'
unset label_create_fails
labels_after=devin-review
labels=devin-review

issues='[{"number": 1, "state": "open", "body": "text\n\n<!-- devin-review:fingerprint=5e22588d5106a694 -->"},
  {"number": 2, "state": "closed", "body": "<!-- devin-review:fingerprint=2f5eda548ebed7ec -->"},
  {"number": 3, "body": null},
  {"number": 4, "body": "quotes <!-- devin-review:fingerprint=zzzz --> which is not a fingerprint"}]'
run_step "$(list "$A" "$B" "$C")"
check "fingerprints in an open and a closed issue: both findings are skipped, the third is filed" \
  '[ "$rc" = 0 ] && [ "$creates" = 1 ] && [ "$(title_n 1)" = "Title C" ]'
check "fingerprints in an open and a closed issue: the summary counts the skips" \
  'grep -qx "devin-review: 3 findings, 1 filed, 2 skipped as already filed, 0 left over because of the limit of 10, 0 failed" "$work/summary.md"'
issues='[]'

# A body that carries another finding's marker must neither hide that finding nor be read back as it.
run_step "$(list "$(finding src/a.txt 3 high "Title A" $'Body A <!-- devin-review:fingerprint=2f5eda548ebed7ec -->\n<!--x-->')" "$B")"
printf '%s\n' \
  'Body A &lt;!-- devin-review:fingerprint=2f5eda548ebed7ec -->' \
  '&lt;!--x-->' \
  '' \
  '- 場所: [src/a.txt:3](https://github.com/o/r/blob/abc123/src/a.txt#L3)' \
  '- 重要度: high' \
  '- モデル: swe-2-1-max' \
  '- 実行: https://github.com/o/r/actions/runs/9' \
  '' \
  '<!-- devin-review:fingerprint=5e22588d5106a694 -->' > "$work/expected.body"
check "a marker inside a finding body: the other finding is still filed" '[ "$rc" = 0 ] && [ "$creates" = 2 ] && [ "$(title_n 2)" = "Title B" ]'
check "a marker inside a finding body: it is escaped in the created body, and the real marker is the only one" \
  'cmp -s "$FAKE/body.1" "$work/expected.body" && [ "$(grep -c "<!-- devin-review" "$FAKE/body.1")" = 1 ]'

issues='[{"number": 1, "state": "open", "body": "<!-- devin-review:fingerprint=5e22588d5106a694 -->\n\ntext\n\n<!-- devin-review:fingerprint=0123456789abcdef -->"}]'
run_step "$(list "$A")"
check "an issue body with two markers: only the last counts, so a finding named by the first is filed" '[ "$rc" = 0 ] && [ "$creates" = 1 ]'
issues='[]'

server=https://ghe.example.test
run_step "$(list "$A")"
check "another server URL: the blob link uses it, not github.com" \
  'grep -qxF -- "- 場所: [src/a.txt:3](https://ghe.example.test/o/r/blob/abc123/src/a.txt#L3)" "$FAKE/body.1"'
server=https://github.com

run_step "$(list "$A" "$(finding src/a.txt 40 low "Title A" "Another body")" "$B")"
check "the same finding twice in one run: filed once" \
  '[ "$rc" = 0 ] && [ "$creates" = 2 ] && [ "$(title_n 1)" = "Title A" ] && [ "$(title_n 2)" = "Title B" ]'
check "the same finding twice in one run: the repeat is counted as skipped" 'grep -q "2 filed, 1 skipped as already filed" "$work/summary.md"'

max=2
run_step "$(list "$B" "$A" "$C" "$D")"
check "MAX_ISSUES=2 over four findings: two issues, the two high ones, in input order" \
  '[ "$rc" = 0 ] && [ "$creates" = 2 ] && [ "$(title_n 1)" = "Title A" ] && [ "$(title_n 2)" = "Title D" ]'
check "MAX_ISSUES=2 over four findings: the summary counts what was left over" \
  'grep -qx "devin-review: 4 findings, 2 filed, 0 skipped as already filed, 2 left over because of the limit of 2, 0 failed" "$work/summary.md"'
max=3
run_step "$(list "$B" "$A" "$C" "$D")"
check "MAX_ISSUES=3: high, high, then medium before low" \
  '[ "$rc" = 0 ] && [ "$creates" = 3 ] && [ "$(title_n 1)" = "Title A" ] && [ "$(title_n 2)" = "Title D" ] && [ "$(title_n 3)" = "Title C" ]'
max=0
run_step "$(list "$A")"
check "MAX_ISSUES=0: nothing is filed and the finding is counted as left over" \
  '[ "$rc" = 0 ] && [ "$creates" = 0 ] && grep -q "1 left over" "$work/summary.md"'
max=ten
run_step "$(list "$A")"
check "MAX_ISSUES that is not a whole number: fails with an error annotation and files nothing" \
  '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out" && [ "$creates" = 0 ]'
max=10

list_fails=1
run_step "$(list "$A" "$B")"
check "listing issues fails: the step fails and files nothing" '[ "$rc" != 0 ] && [ "$creates" = 0 ]'
unset list_fails
label_fails=1
run_step "$(list "$A" "$B")"
check "listing labels fails: the step fails and files nothing" '[ "$rc" != 0 ] && [ "$creates" = 0 ]'
unset label_fails

create_rc=$'1\n'
run_step "$(list "$A" "$B" "$C")"
check "the first create fails: the other two are still attempted" '[ "$creates" = 3 ]'
check "the first create fails: the step exits non-zero with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::.*$fp_a" "$work/step.out"'
check "the first create fails: the summary counts it" 'grep -qx "devin-review: 3 findings, 2 filed, 0 skipped as already filed, 0 left over because of the limit of 10, 1 failed" "$work/summary.md"'
create_rc=

run_step '[]'
check "no findings: exits 0 and files nothing" '[ "$rc" = 0 ] && [ "$creates" = 0 ] && grep -q "0 findings, 0 filed" "$work/summary.md"'

issues='[{"number": 1, "state": "open", "body": "<!-- devin-review:fingerprint=5e22588d5106a694 -->", "pull_request": {"url": "https://api.github.com/repos/o/r/pulls/1"}}]'
run_step "$(list "$A")"
check "a fingerprint only in a pull request: the finding is filed" '[ "$rc" = 0 ] && [ "$creates" = 1 ]'
issues='[]'

# U+200B, written as bytes so no invisible character is in this file.
z=$(printf '\342\200\213')
run_step "$(list "$(finding src/a.txt 3 high "Title A" 'ask @alice @Bob @_c @-d @9 @@eve, (@h) mail me@example.com, a/b@v4, `@f` @g `x`, あ@い, @ g, end @')")"
check "@name in the body: a zero-width space follows the @; code spans, an @ inside a word and other @ are left" \
  '[ "$(head -n 1 "$FAKE/body.1")" = "ask @${z}alice @${z}Bob @${z}_c @${z}-d @${z}9 @@${z}eve, (@${z}h) mail me@example.com, a/b@v4, \`@f\` @${z}g \`x\`, あ@い, @ g, end @" ]'
run_step "$(list "$(finding src/a.txt 3 high "Title A" $'```ts\nimport "@types/node"\n@dec\n```\n@alice\n```\n@open')")"
check "@name in a fenced block: left as it is; after it and after an unclosed fence it is not a mention" \
  '[ "$(head -n 7 "$FAKE/body.1" | tr "\n" "|")" = "\`\`\`ts|import \"@types/node\"|@dec|\`\`\`|@${z}alice|\`\`\`|@${z}open|" ]'
check "@ in the body: the fingerprint is that of the path and title" 'grep -qxF "<!-- devin-review:fingerprint=5e22588d5106a694 -->" "$FAKE/body.1"'

run_step "$(list "$(finding src/@scope.txt 3 high "Title @x" "Body")")"
check "@ outside the body: the title and the footer's path are left as they are" \
  '[ "$(title_n 1)" = "Title @x" ] && grep -qF -- "- 場所: [src/@scope.txt:3](" "$FAKE/body.1" && ! grep -qF "$z" "$FAKE/body.1"'

# The footer of finding A, and the line break before it and after it, are 198 characters.
# Not jq -Rs: it counts a character that straddles two of its read buffers more than once.
chars() { python3 -I -c 'import sys; print(len(open(sys.argv[1], encoding="utf-8").read()))' "$FAKE/body.1"; }
footer_a() {
  printf '%s\n' \
    '' \
    '- 場所: [src/a.txt:3](https://github.com/o/r/blob/abc123/src/a.txt#L3)' \
    '- 重要度: high' \
    '- モデル: swe-2-1-max' \
    '- 実行: https://github.com/o/r/actions/runs/9' \
    '' \
    '<!-- devin-review:fingerprint=5e22588d5106a694 -->'
}
# repeat <text> <times>
repeat() { jq -nr --arg t "$1" --argjson n "$2" '$t * $n'; }
# cut_ok: the body was cut to the limit, says so on its own line, and ends with the whole footer.
cut_ok() {
  { echo '(以下省略)'; footer_a; } > "$work/expected.tail"
  [ "$rc" = 0 ] && [ "$(chars)" = 65536 ] && tail -n 8 "$FAKE/body.1" | cmp -s - "$work/expected.tail"
}

run_step "$(list "$(finding src/a.txt 3 high "Title A" "$(repeat x 65338)")")"
check "a final body of exactly 65536 characters: not cut" \
  '[ "$rc" = 0 ] && [ "$(chars)" = 65536 ] && ! grep -qF "(以下省略)" "$FAKE/body.1" && [ "$(head -n 1 "$FAKE/body.1" | tr -d "\n" | wc -c)" = 65338 ]'
run_step "$(list "$(finding src/a.txt 3 high "Title A" "$(repeat x 65339)")")"
check "a final body one character over: cut to 65536 with the footer intact" 'cut_ok'

run_step "$(list "$(finding src/a.txt 3 high "Title A" "$(repeat "@a " 20000)x")")"
check "60001 characters of @a: cut to 65536 with the footer intact" 'cut_ok'
run_step "$(list "$(finding src/a.txt 3 high "Title A" "$(repeat '<!--' 15000)")")"
check "60000 characters of <!--: cut to 65536 with the footer intact, no marker from the model" \
  'cut_ok && [ "$(grep -o "<!--" "$FAKE/body.1" | wc -l)" = 1 ]'

finish
