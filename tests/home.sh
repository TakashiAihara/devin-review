#!/usr/bin/env bash
# Runs the "Write the Devin home" step of review.yml and checks what it leaves in the home.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Write the Devin home"

home="$work/rt/devin-review/home"

# run_home <key> [instructions.md content] [reported.md content] [otel-logs-endpoint] [OTEL_AUTHORIZATION]
run_home() {
  rm -rf "$work/rt"
  (umask 077; mkdir -p "$home")
  [ -z "${2:-}" ] || printf '%s' "$2" > "$home/instructions.md"
  [ -z "${3:-}" ] || printf '%s' "$3" > "$home/reported.md"
  rc=0
  RUNNER_TEMP="$work/rt" DEVIN_API_KEY="$1" REPO_OWNER=some-owner REPO=some-owner/some-repo OTEL_LOGS_ENDPOINT="${4:-}" OTEL_AUTHORIZATION="${5:-}" bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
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
check "key with whitespace: the trimmed key is masked, and the log holds it only in that command" \
  'grep -qx "::add-mask::sk-abcd_9-Z" "$work/step.out" && [ "$(grep -c "sk-ab" "$work/step.out")" = 1 ]'

cfg="$home/.config/devin/config.json"
check "config.json: every read_config_from source is false, including agents_standard and cloud" \
  'jq -e ".read_config_from == {claude: false, cursor: false, windsurf: false, copilot: false, codex: false, kiro: false, opencode: false, zed: false, agents_standard: false, cloud: false}" "$cfg" > /dev/null'
check "config.json: the deny list is exactly the specified one" \
  'jq -e ".permissions.deny == [\"exec\", \"edit\", \"write\", \"Fetch(https://*)\", \"Fetch(http://*)\", \"mcp__*\", \"Read(/devin-home/**)\", \"web_search\", \"webfetch\", \"browser_preview\", \"read_page_content\", \"run_subagent\", \"read_subagent\", \"add_workspace_directory\", \"request_scope\", \"mcp_call_tool\", \"mcp_list_servers\", \"mcp_list_tools\", \"mcp_read_resource\", \"notebook_edit\", \"write_to_process\", \"kill_shell\", \"skill\", \"grep\"]" "$cfg" > /dev/null'
check "config.json: permissions holds nothing but deny" 'jq -e ".permissions | keys == [\"deny\"]" "$cfg" > /dev/null'
check "config.json: auto updates and subagents are off" 'jq -e ".auto_update == false and .subagents_enabled == false" "$cfg" > /dev/null'
check "config.json: it has no other top-level key" 'jq -e "keys == [\"auto_update\", \"permissions\", \"read_config_from\", \"subagents_enabled\"]" "$cfg" > /dev/null'

cp "$cfg" "$work/without-otel.json"
run_home 'sk-abcd' '' '' https://otel.example.com/v1/logs $'Bearer otel-TOKEN9\r\n'
check "otel: config.json gains exactly this block, both disable flags on" \
  '[ "$rc" = 0 ] && jq -e ".otel == {logs_endpoint: \"https://otel.example.com/v1/logs\", headers: {Authorization: \"Bearer otel-TOKEN9\", \"User-Agent\": \"devin-review\"}, log_export_interval_ms: 1000, disable_user_prompt_logging: true, disable_tool_logging: true, resource_attributes: {place: \"actions\", repo: \"some-owner/some-repo\"}}" "$cfg" > /dev/null'
check "otel: the rest of config.json is unchanged" '[ "$(jq -S "del(.otel)" "$cfg")" = "$(jq -S . "$work/without-otel.json")" ]'
check "otel: config.json is mode 600 and nothing else in the home holds the token" \
  '[ -n "$(find "$cfg" -perm 600)" ] && [ "$(grep -rlF "otel-TOKEN9" "$home")" = "$cfg" ]'
check "otel: the token alone is masked, and the log holds it only in that command" \
  'grep -qx "::add-mask::otel-TOKEN9" "$work/step.out" && [ "$(grep -c "otel-TOKEN9" "$work/step.out")" = 1 ]'

run_home $'  sk-ab \t cd_9-Z \r\n\n'
check "prompt.md: starts with the review prompt" '[ "$(head -n 1 "$home/prompt.md")" = "You are reviewing the whole repository checked out at /repo. Read the code with your read and find_file_by_name tools; you cannot search file contents, run commands, edit files or fetch URLs, and you must not try." ]'
check "prompt.md: with no instructions it ends with the prompt and whose repository it is" \
  '[ "$(tail -n 3 "$home/prompt.md")" = "$(printf "%s\n" "Reply with [] when you find nothing." "" "The repository belongs to some-owner. Its own reusable workflows and actions (uses: some-owner/...) are referenced by @main on purpose; do not report that they are not pinned to a commit.")" ]'
check "prompt.md: with no instructions there is no instructions heading" '! grep -q "^## Instructions for this repository" "$home/prompt.md"'

run_home 'sk-abcd' $'Be strict.\n'
printf '%s\n' '' '## Instructions for this repository' '' 'Be strict.' > "$work/expected.tail"
check "prompt.md: non-empty instructions follow under a heading" \
  '[ "$rc" = 0 ] && [ "$(tail -n 4 "$home/prompt.md")" = "$(cat "$work/expected.tail")" ]'
check "prompt.md: the review prompt is still first when instructions follow" \
  '[ "$(head -n 1 "$home/prompt.md")" = "You are reviewing the whole repository checked out at /repo. Read the code with your read and find_file_by_name tools; you cannot search file contents, run commands, edit files or fetch URLs, and you must not try." ] && grep -qx "Reply with \[\] when you find nothing." "$home/prompt.md"'

run_home 'sk-abcd' $'Be strict.\n' $'\nAlready reported (do not report these again, even in other words):\n\n- open src/a.txt: Title A\n- closed Title B\n'
printf '%s\n' '' '## Instructions for this repository' '' 'Be strict.' '' 'Already reported (do not report these again, even in other words):' '' '- open src/a.txt: Title A' '- closed Title B' > "$work/expected.tail"
check "prompt.md: the reported issues follow the instructions" \
  '[ "$rc" = 0 ] && [ "$(tail -n 9 "$home/prompt.md")" = "$(cat "$work/expected.tail")" ] && [ "$(head -n 1 "$home/prompt.md")" = "You are reviewing the whole repository checked out at /repo. Read the code with your read and find_file_by_name tools; you cannot search file contents, run commands, edit files or fetch URLs, and you must not try." ]'

run_home 'sk-abcd' '' $'\nAlready reported (do not report these again, even in other words):\n\n- open Title A\n'
check "prompt.md: the reported issues alone end the prompt" \
  '[ "$(tail -n 3 "$home/prompt.md")" = "$(printf "Already reported (do not report these again, even in other words):\n\n- open Title A")" ] && ! grep -q "^## Instructions for this repository" "$home/prompt.md"'

for bad in 'sk-LEAKCHECK-9f3a"x' $'sk-LEAKCHECK-9f3a\x27' 'sk-LEAKCHECK-9f3a.b' 'sk-LEAKCHECK-é' 'sk-LEAKCHECK$(id)' $'sk-LEAKCHECK\fb'; do
  run_home "$bad"
  check "refused key '${bad:0:12}...': fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out"'
  check "refused key '${bad:0:12}...': the output holds no part of the key" '! grep -qi "leakcheck" "$work/step.out" && ! grep -q "9f3a" "$work/step.out"'
  check "refused key '${bad:0:12}...': no credentials file is written" '[ ! -e "$creds" ]'
  check "refused key '${bad:0:12}...': nothing is masked" '! grep -q "add-mask" "$work/step.out"'
done

run_home $' \t\r\n '
check "key empty after trimming: fails with an error annotation" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out" && [ ! -e "$creds" ]'

finish
