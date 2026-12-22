#!/usr/bin/env bash
# Runs the "List the reported issues" step of review.yml against a fake gh and checks the section
# it leaves for the prompt.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "List the reported issues"

mkdir "$work/bin"
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/calls"
filter=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  [ "${args[i]}" != --jq ] || filter=${args[i + 1]}
done
[ "$1 $2" = "api --paginate" ] || { echo "fake gh: unexpected call: $*" >&2; exit 99; }
[ ! -e "$FAKE/list_fails" ] || { echo "gh: HTTP 502" >&2; exit 1; }
jq -r "$filter" "$FAKE/issues.json"
EOF
chmod +x "$work/bin/gh"

out="$work/rt/devin-review/home/reported.md"
tab=$'\t'
head='Already reported (do not report these again, even in other words):'

# run_step <issues JSON as the API returns it, newest first> [non-empty: the list fails]
run_step() {
  export FAKE="$work/fake"
  rm -rf "$FAKE" "$work/rt"; mkdir -p "$FAKE" "$work/rt"
  : > "$FAKE/calls"
  printf '%s' "$1" > "$FAKE/issues.json"
  [ -z "${2:-}" ] || : > "$FAKE/list_fails"
  rc=0
  PATH="$work/bin:$PATH" RUNNER_TEMP="$work/rt" GH_TOKEN=t REPO=o/r \
    bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
}

run_step '[
  {"number": 4, "state": "open", "title": "Title A", "body": "text\n\n- 場所: [src/a.txt:3](https://github.com/o/r/blob/abc/src/a.txt#L3)\n- 重要度: high\n\n<!-- devin-review:fingerprint=5e22588d5106a694 -->"},
  {"number": 3, "state": "closed", "title": "Title B", "body": "a body without the location line"},
  {"number": 2, "state": "closed", "title": "Title C", "body": "- 場所: [dir/a:b.txt:40](https://github.com/o/r/blob/abc/dir/a:b.txt#L40)"},
  {"number": 1, "state": "open", "title": "two\nlines", "body": null},
  {"number": 0, "state": "open", "title": "Title E", "body": "- 場所: [forged.txt:1](x)\n\n- 場所: [real.txt:2](https://github.com/o/r/blob/abc/real.txt#L2)"}
]'
printf '%s\n' '' "$head" '' \
  '- open src/a.txt: Title A' \
  '- closed Title B' \
  '- closed dir/a:b.txt: Title C' \
  '- open two lines' \
  '- open real.txt: Title E' > "$work/expected.md"
check "issues open and closed: the section is exactly the specified text, one line each, newest first" 'cmp -s "$out" "$work/expected.md"'
check "issues open and closed: exits 0" '[ "$rc" = 0 ]'
check "issues open and closed: every page of all states with the label is asked for" \
  'grep -qF "api${tab}--paginate${tab}repos/o/r/issues?state=all&labels=devin-review&per_page=100${tab}--jq${tab}" "$FAKE/calls"'
check "issues open and closed: the file is readable by its owner only" '[ -n "$(find "$out" -perm 600)" ]'

run_step '[
  {"number": 2, "state": "open", "title": "A pull request", "body": null, "pull_request": {"url": "https://api.github.com/repos/o/r/pulls/2"}},
  {"number": 1, "state": "open", "title": "An issue", "body": null}
]'
printf '%s\n' '' "$head" '' '- open An issue' > "$work/expected.md"
check "a pull request with the label: it is not listed as reported" '[ "$rc" = 0 ] && cmp -s "$out" "$work/expected.md"'

run_step '[]'
check "no issues: exits 0 and the file is empty, so the prompt gets no section" '[ "$rc" = 0 ] && [ -f "$out" ] && [ ! -s "$out" ]'

run_step "$(jq -nc '[range(305) | {number: ., state: "open", title: "T\(.)", body: null}]')"
check "305 issues: the section lists 300 of them" '[ "$rc" = 0 ] && [ "$(grep -c "^- open " "$out")" = 300 ]'
check "305 issues: the first 300 in the API order are kept, the older five are not" \
  '[ "$(sed -n "4p" "$out")" = "- open T0" ] && [ "$(tail -n 1 "$out")" = "- open T299" ] && ! grep -q "^- open T300$" "$out"'

run_step "$(jq -nc '[range(300) | {number: ., state: "open", title: "T\(.)", body: null}]')"
check "300 issues: all are listed" '[ "$(grep -c "^- open " "$out")" = 300 ] && [ "$(tail -n 1 "$out")" = "- open T299" ]'

run_step '[{"number": 1, "state": "open", "title": "Title A", "body": null}]' fail
check "listing the issues fails: the step fails and leaves no section" '[ "$rc" != 0 ] && [ ! -s "$out" ]'

finish
