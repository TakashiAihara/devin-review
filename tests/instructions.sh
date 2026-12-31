#!/usr/bin/env bash
# Runs the "Write the review instructions" step of review.yml inside a throwaway git repository.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Write the review instructions"

repo="$work/repo"
out="$work/rt/devin-review/home/instructions.md"

# run_step [the contents of .github/devin-review.yaml on the base; absent when not given] [its
# contents on the head]: a base commit, then a head that changes src/a.ts and docs/x.md only.
run_step() {
  rm -rf "$repo" "$work/rt"
  mkdir -p "$repo/src" "$repo/docs" "$repo/.github" "$work/rt"
  git -C "$repo" init -q
  : > "$repo/src/a.ts"; : > "$repo/docs/x.md"; : > "$repo/docs/unchanged.py"
  if [ $# -gt 0 ]; then printf '%s\n' "$1" > "$repo/.github/devin-review.yaml"; fi
  git -C "$repo" add .; git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q -m base
  base=$(git -C "$repo" rev-parse HEAD)
  echo a >> "$repo/src/a.ts"; echo x >> "$repo/docs/x.md"
  if [ $# -gt 1 ]; then printf '%s\n' "$2" > "$repo/.github/devin-review.yaml"; fi
  git -C "$repo" add .; git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q -m head
  rc=0
  (cd "$repo" && RUNNER_TEMP="$work/rt" BASE_SHA="$base" MERGE_BASE="$base" HEAD_SHA="$(git rev-parse HEAD)" bash -eo pipefail "$work/step.sh") > "$work/step.out" 2>&1 || rc=$?
}
# expect_fail <name> <yaml> [text the output must contain]
expect_fail() {
  run_step "$2"
  check "$1: fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error" "$work/step.out"'
  want=${3:-}
  [ -z "$want" ] || check "$1: the message says what is wrong" 'grep -qF -- "$want" "$work/step.out"'
}

run_step
check "no config file: exits 0 and writes an empty instructions file" '[ "$rc" = 0 ] && [ -f "$out" ] && [ ! -s "$out" ]'

run_step 'reviews:
  instructions: Be strict.'
printf 'Be strict.\n' > "$work/expected"
check "reviews.instructions alone: it is the whole file" '[ "$rc" = 0 ] && cmp -s "$out" "$work/expected"'

run_step 'reviews:
  instructions: Global rule.
  path_instructions:
    - path: "**/*.ts"
      instructions: TS rule.
    - path: "docs/**/*.py"
      instructions: Python rule.
    - path: "docs/*.md"
      instructions: Docs rule.'
printf 'Global rule.\n\n### Files matching **/*.ts\n\nTS rule.\n\n### Files matching docs/*.md\n\nDocs rule.\n' > "$work/expected"
check "path entries: instructions first, then the entries that match a changed file, in order" '[ "$rc" = 0 ] && cmp -s "$out" "$work/expected"'
check "path entries: the one matching only an unchanged file is left out" '! grep -q "Python rule" "$out"'
check "path entries: the log says how many were read and which did not match" \
  'grep -qx "3 path entries read, 2 matched" "$work/step.out" && grep -qx "docs/\*\*/\*.py: no changed file" "$work/step.out"'

run_step 'reviews:
  path_instructions:
    - path: "src"
      instructions: Directory rule.'
check "path entries alone: a directory name matches the files under it" '[ "$rc" = 0 ] && grep -q "Directory rule" "$out"'

expect_fail "an entry without path" 'reviews:
  path_instructions:
    - instructions: No path.' "needs a path and instructions"
expect_fail "an entry without instructions" 'reviews:
  path_instructions:
    - path: "src/**"' "needs a path and instructions"
expect_fail "an entry that is not a map" 'reviews:
  path_instructions:
    - just a string' "needs a path and instructions"
expect_fail "a brace glob" 'reviews:
  path_instructions:
    - path: "**/*.{ts,js}"
      instructions: Rule.' "braces, extglob"
expect_fail "a leading ! glob" 'reviews:
  path_instructions:
    - path: "!src/**"
      instructions: Rule.' "braces, extglob"
expect_fail "a leading # glob" 'reviews:
  path_instructions:
    - path: "#src/**"
      instructions: Rule.' "braces, extglob"
expect_fail "an extglob" 'reviews:
  path_instructions:
    - path: "src/+(a|b).ts"
      instructions: Rule.' "braces, extglob"
expect_fail "a file with neither key" 'reviews:
  path_instruction:
    - path: "src/**"
      instructions: Rule.' "needs reviews.instructions or reviews.path_instructions"
expect_fail "a file with no reviews key" 'instructions: Be strict.' "needs reviews.instructions or reviews.path_instructions"
expect_fail "path_instructions that is not a list" 'reviews:
  path_instructions:
    path: "src/**"' "must be a list"
expect_fail "reviews.instructions that is a list" 'reviews:
  instructions:
    - Be strict.' "must be a string"
expect_fail "reviews.instructions over 20000 characters" "reviews:
  instructions: $(head -c 20001 /dev/zero | tr '\0' 'a')" "over 20000 characters"
expect_fail "an entry's instructions over 20000 characters" "reviews:
  path_instructions:
    - path: \"src/**\"
      instructions: $(head -c 20001 /dev/zero | tr '\0' 'a')" "over 20000 characters"
expect_fail "a file that is not YAML" 'reviews: [unclosed' "not valid YAML"

run_step 'reviews:
  instructions: " \n\t "
  path_instructions:
    - path: "src/**"
      instructions: Rule.'
printf '\n### Files matching src/**\n\nRule.\n' > "$work/expected"
check "a whitespace-only reviews.instructions next to a path entry: treated as absent, only the entry is written" '[ "$rc" = 0 ] && cmp -s "$out" "$work/expected"'
check "a whitespace-only reviews.instructions: the log says it was ignored" 'grep -qx "reviews.instructions is blank, ignored" "$work/step.out"'
expect_fail "an empty reviews.instructions and nothing else" 'reviews:
  instructions: ""' "needs reviews.instructions or reviews.path_instructions"
expect_fail "a whitespace-only reviews.instructions and nothing else" 'reviews:
  instructions: "  \n  "' "needs reviews.instructions or reviews.path_instructions"

run_step "reviews:
  instructions: $(head -c 20000 /dev/zero | tr '\0' 'a')"
check "reviews.instructions of exactly 20000 characters: accepted" '[ "$rc" = 0 ] && [ "$(wc -c < "$out")" -eq 20001 ]'

run_step 'reviews:
  instructions: Base rule.' 'reviews:
  instructions: Head rule.'
check "a pull request that edits the file: the base's version is used" '[ "$rc" = 0 ] && [ "$(cat "$out")" = "Base rule." ]'

finish
