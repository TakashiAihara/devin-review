#!/usr/bin/env bash
# Runs the steps of review.yml that only a self-hosted runner needs: the check of its tools, and the
# ones that leave nothing of a run behind. docker, id and sleep are fakes; no container starts.
set -euo pipefail

. "$(dirname "$0")/lib.sh"

extract review "Check the runner"
cp "$work/step.sh" "$work/check.sh"
bash_bin=$(command -v bash)

# tools <name...>: a PATH that holds only these, each one exiting 0.
tools() {
  rm -rf "$work/tools"; mkdir "$work/tools"
  for tool in "$@"; do printf '#!%s\nexit 0\n' "$bash_bin" > "$work/tools/$tool"; chmod +x "$work/tools/$tool"; done
}
run_check() {
  rc=0
  PATH="$work/tools" "$bash_bin" -eo pipefail "$work/check.sh" > "$work/step.out" 2>&1 || rc=$?
}

tools docker gh git jq python3
run_check
check "a runner with every tool: passes and prints nothing" '[ "$rc" = 0 ] && [ ! -s "$work/step.out" ]'
tools docker git python3
run_check
check "a runner without gh and jq: fails and names both" '[ "$rc" = 1 ] && grep -qx "::error::The runner lacks: gh jq (see README)" "$work/step.out"'
tools docker gh git jq python3
printf '#!%s\nexit 1\n' "$bash_bin" > "$work/tools/python3"
run_check
check "an old python3: fails and says which version is needed" '[ "$rc" = 1 ] && grep -q "^::error::.*python3 is older than 3.10 or has no sqlite3 module" "$work/step.out"'
tools docker gh git jq python3
printf '#!%s\n[ "$1" != info ]\n' "$bash_bin" > "$work/tools/docker"
run_check
check "a Docker daemon out of reach: fails and says so" '[ "$rc" = 1 ] && grep -q "^::error::.*cannot reach a Docker daemon" "$work/step.out"'

extract review "Stop the container"
cp "$work/step.sh" "$work/stop.sh"
mkdir "$work/bin"
# inspect finds the container as many times as $FAKE/alive says.
cat > "$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/docker_calls"
if [ "$1 $2" = "container inspect" ]; then
  alive=$(cat "$FAKE/alive")
  [ "$alive" -gt 0 ] || exit 1
  echo $((alive - 1)) > "$FAKE/alive"
fi
EOF
cat > "$work/bin/id" <<'EOF'
#!/usr/bin/env bash
case "$1" in -u) cat "$FAKE/uid" ;; -g) echo 4343 ;; *) exit 99 ;; esac
EOF
printf '#!/usr/bin/env bash\n' > "$work/bin/sleep"
chmod +x "$work/bin/"*
me=$(id -u)
tab=$'\t'
home="$work/rt/devin-review/home"

# run_stop <container id or empty> <times inspect still finds it> <uid of the runner>
run_stop() {
  export FAKE="$work/fake"
  rm -rf "$FAKE" "$work/rt"; mkdir -p "$FAKE" "$home/out"
  : > "$FAKE/docker_calls"; echo "$2" > "$FAKE/alive"; echo "$3" > "$FAKE/uid"
  [ -z "$1" ] || printf '%s' "$1" > "$work/rt/devin-review/cid"
  rc=0
  PATH="$work/bin:$PATH" RUNNER_TEMP="$work/rt" bash -eo pipefail "$work/stop.sh" > "$work/step.out" 2>&1 || rc=$?
}

run_stop "" 0 "$me"
check "no container was started: passes without calling docker" '[ "$rc" = 0 ] && [ ! -s "$FAKE/docker_calls" ]'
run_stop abc123 0 "$me"
check "a container id: that container is removed by force" '[ "$rc" = 0 ] && [ "$(head -n 1 "$FAKE/docker_calls")" = "rm${tab}-f${tab}abc123${tab}" ]'
check "a home the runner owns: no second container" '! grep -q "^run" "$FAKE/docker_calls"'
run_stop abc123 3 "$me"
check "a container that takes a moment to go: waited for" '[ "$rc" = 0 ] && [ "$(grep -c "^container" "$FAKE/docker_calls")" = 4 ]'
run_stop abc123 99 "$me"
check "a container that stays: the step fails and says so" '[ "$rc" = 1 ] && grep -q "^::error::.*could not be removed" "$work/step.out"'
run_stop abc123 0 $((me + 1))
check "files of another user in the home: handed back to the runner's uid and gid, with only the home mounted" \
  '[ "$rc" = 0 ] && grep -Eqx "run${tab}--rm${tab}-v${tab}$home:/devin-home${tab}node:22@sha256:[0-9a-f]{64}${tab}chown${tab}-R${tab}$((me + 1)):4343${tab}/devin-home${tab}" "$FAKE/docker_calls"'

extract review "Take the workspace back"
# run_back <uid of the runner> [container id an earlier run left with its files]
run_back() {
  rm -rf "$work/space" "$work/rt"; mkdir -p "$work/space/.git" "$work/rt/other"
  [ -z "${2:-}" ] || { mkdir -p "$home"; printf "%s" "$2" > "$work/rt/devin-review/cid"; }
  : > "$FAKE/docker_calls"; echo "$1" > "$FAKE/uid"
  rc=0
  PATH="$work/bin:$PATH" GITHUB_WORKSPACE="$work/space" RUNNER_TEMP="$work/rt" bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
}
run_back "$me"
check "a workspace the runner owns: docker is not called" '[ "$rc" = 0 ] && [ ! -s "$FAKE/docker_calls" ]'
run_back $((me + 1))
check "a workspace with files of another user: handed back to the runner's uid and gid, with only the workspace mounted" \
  '[ "$rc" = 0 ] && grep -Eqx "run${tab}--rm${tab}-v${tab}$work/space:/taken${tab}node:22@sha256:[0-9a-f]{64}${tab}chown${tab}-R${tab}$((me + 1)):4343${tab}/taken${tab}" "$FAKE/docker_calls"'
run_back $((me + 1)) dead123
check "the container of a run whose runner died: removed before anything else" '[ "$(head -n 1 "$FAKE/docker_calls")" = "rm${tab}-f${tab}dead123${tab}" ]'
check "files of a run whose runner died: handed back too, then removed, and nothing next to them" \
  '[ "$rc" = 0 ] && grep -qF "${tab}$work/rt/devin-review:/taken${tab}" "$FAKE/docker_calls" && [ ! -e "$work/rt/devin-review" ] && [ -d "$work/rt/other" ]'

extract review "Remove the files of this run"
mkdir -p "$work/rt/devin-review/home" "$work/rt/other"
RUNNER_TEMP="$work/rt" bash -eo pipefail "$work/step.sh"
check "the run's directory is removed, and nothing next to it" '[ ! -e "$work/rt/devin-review" ] && [ -d "$work/rt/other" ]'

finish
