#!/usr/bin/env bash
# Runs the "Write the Devin home" step of review.yml and checks what it leaves in the home.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Write the Devin home"

home="$work/rt/devin-review/home"

# run_home <key> [instructions.md content]
run_home() {
  rm -rf "$work/rt"
  (umask 077; mkdir -p "$home")
  [ -z "${2:-}" ] || printf '%s' "$2" > "$home/instructions.md"
  rc=0
  RUNNER_TEMP="$work/rt" DEVIN_API_KEY="$1" bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
}

# Spaces, a tab and a CR sit inside the key too: every whitespace character goes.
run_home $'  sk-ab \t cd_9-Z \r\n\n'
creds="$home/.local/share/devin/credentials.toml"
printf '%s\n' \
  'windsurf_api_key = "sk-abcd_9-Z"' \
  'api_server_url = "https://server.codeium.com"' \
  'devin_webapp_host = "app.devin.ai"' \
  'devin_api_url = "https://api.devin.ai"' > "$work/expected.toml"
check "key with whitespace: exits 0" '[ "$rc" = 0 ]'
check "key with whitespace: credentials.toml is exactly the four lines" 'cmp -s "$creds" "$work/expected.toml"'
check "key with whitespace: credentials.toml is mode 600" '[ -n "$(find "$creds" -perm 600)" ]'
check "key with whitespace: the directory holding it is mode 700" '[ -n "$(find "$home/.local/share/devin" -maxdepth 0 -perm 700)" ]'
check "key with whitespace: the key is not in the log" '! grep -q "sk-ab" "$work/step.out"'

cfg="$home/.config/devin/config.json"
check "config.json: every read_config_from source is false" \
  'jq -e ".read_config_from == {claude: false, cursor: false, windsurf: false, copilot: false, codex: false, kiro: false, opencode: false, zed: false}" "$cfg" > /dev/null'
check "config.json: the deny list is exactly the specified one" \
  'jq -e ".permissions.deny == [\"exec\", \"edit\", \"write\", \"Fetch(https://*)\", \"Fetch(http://*)\", \"mcp__*\", \"Read(/devin-home/**)\"]" "$cfg" > /dev/null'
check "config.json: permissions holds nothing but deny" 'jq -e ".permissions | keys == [\"deny\"]" "$cfg" > /dev/null'

check "prompt.md: starts with the review prompt" '[ "$(head -n 1 "$home/prompt.md")" = "You are reviewing the whole repository checked out at /repo. Read the code with your read, grep and glob tools; you cannot run commands, edit files or fetch URLs, and you must not try." ]'
check "prompt.md: with no instructions it ends with the prompt" '[ "$(tail -n 1 "$home/prompt.md")" = "Reply with [] when you find nothing." ]'
check "prompt.md: with no instructions there is no instructions heading" '! grep -q "^## Instructions for this repository" "$home/prompt.md"'

run_home 'sk-abcd' $'Be strict.\n'
printf '%s\n' '' '## Instructions for this repository' '' 'Be strict.' > "$work/expected.tail"
check "prompt.md: non-empty instructions follow under a heading" \
  '[ "$rc" = 0 ] && [ "$(tail -n 4 "$home/prompt.md")" = "$(cat "$work/expected.tail")" ]'

for bad in 'sk-LEAKCHECK-9f3a"x' $'sk-LEAKCHECK-9f3a\x27' 'sk-LEAKCHECK-9f3a.b' 'sk-LEAKCHECK-é' 'sk-LEAKCHECK$(id)' $'sk-LEAKCHECK\fb'; do
  run_home "$bad"
  check "refused key '${bad:0:12}...': fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out"'
  check "refused key '${bad:0:12}...': the output holds no part of the key" '! grep -qi "leakcheck" "$work/step.out" && ! grep -q "9f3a" "$work/step.out"'
  check "refused key '${bad:0:12}...': no credentials file is written" '[ ! -e "$creds" ]'
done

run_home $' \t\r\n '
check "key empty after trimming: fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out" && [ ! -e "$creds" ]'

finish
