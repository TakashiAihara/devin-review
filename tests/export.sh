#!/usr/bin/env bash
# Runs the "Export the repository" step of review.yml inside a throwaway git repository.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Export the repository"

repo="$work/repo"
export_dir="$work/rt/devin-review/repo"

# run_step: a repository whose commit holds src/a.txt, docs/.devin-notes and a .devin/ directory
# (or a symlink named .devin when $1 is link).
run_step() {
  rm -rf "$repo" "$work/rt"
  mkdir -p "$repo/src" "$repo/docs" "$work/rt"
  git -C "$repo" init -q
  printf 'A $Format:%%H$\n' > "$repo/src/a.txt"; printf 'N\n' > "$repo/docs/.devin-notes"
  # git archive would leave docs/.devin-notes out and expand the placeholder in src/a.txt.
  printf 'docs/.devin-notes export-ignore\nsrc/a.txt export-subst\n' > "$repo/.gitattributes"
  if [ "${1:-}" = link ]; then
    mkdir "$repo/elsewhere"; printf '{}\n' > "$repo/elsewhere/config.json"
    ln -s elsewhere "$repo/.devin"
    git -C "$repo" add elsewhere
  else
    mkdir "$repo/.devin" "$repo/src/.devin"; printf '{"hooks": "run"}\n' > "$repo/.devin/config.json"; printf '{}\n' > "$repo/.devin/mcp_config.json"
    printf '{"hooks": "run"}\n' > "$repo/src/.devin/config.json"
    git -C "$repo" add .devin/config.json .devin/mcp_config.json src/.devin/config.json
  fi
  git -C "$repo" add src/a.txt docs/.devin-notes .gitattributes
  [ "${1:-}" != link ] || git -C "$repo" add .devin
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q -m init
  # On disk but not committed.
  printf 'U\n' > "$repo/src/untracked.txt"
  rc=0
  (cd "$repo" && RUNNER_TEMP="$work/rt" bash -eo pipefail "$work/step.sh") > "$work/step.out" 2>&1 || rc=$?
}

run_step
check "a repository with a .devin directory: exits 0" '[ "$rc" = 0 ]'
check "a repository with a .devin directory: .devin is not in the export" '[ ! -e "$export_dir/.devin" ] && [ ! -L "$export_dir/.devin" ]'
check "a nested .devin directory: it is not in the export either" '[ ! -e "$export_dir/src/.devin" ]'
check "a repository with a .devin directory: the other committed files are, with their content" \
  '[ "$(cat "$export_dir/src/a.txt")" = "A \$Format:%H\$" ] && [ "$(cat "$export_dir/docs/.devin-notes")" = N ]'
check "a repository with a .devin directory: a file that is not committed is not" '[ ! -e "$export_dir/src/untracked.txt" ]'
check "a repository with a .devin directory: the export holds nothing else" \
  '[ "$(cd "$export_dir" && find . -type f | LC_ALL=C sort | tr "\n" " ")" = "./.gitattributes ./docs/.devin-notes ./src/a.txt " ]'
check "a repository with a .devin directory: the checkout itself keeps its .devin" '[ -f "$repo/.devin/config.json" ]'

run_step link
check "a .devin symlink: it is not in the export, whatever it points to" '[ "$rc" = 0 ] && [ ! -e "$export_dir/.devin" ] && [ ! -L "$export_dir/.devin" ]'
check "a .devin symlink: the directory it pointed to is exported as any other" '[ -f "$export_dir/elsewhere/config.json" ]'

finish
