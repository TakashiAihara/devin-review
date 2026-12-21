#!/usr/bin/env bash
# Runs the "Run Devin" step of review.yml with a fake docker, which runs the script handed to the
# container on this machine with the container's /devin-home mapped to the real mount source,
# and fake npm, timeout and devin. Nothing here starts a container or calls Devin.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Run Devin"

mkdir "$work/bin"
cat > "$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/docker_calls"
home=
for a in "$@"; do case "$a" in *:/devin-home) home=${a%:/devin-home} ;; esac; done
# Everything after the image is the container's command: bash -c <script> bash <args>.
shift $(($(printf '%s\n' "$@" | grep -n '^node:22@' | cut -d: -f1)))
[ "$1 $2" = "bash -c" ] || { echo "fake docker: unexpected command: $*" >&2; exit 99; }
script=${3//\/devin-home/$home}
shift 3
exec bash -c "$script" "$@"
EOF
cat > "$work/bin/npm" <<'EOF'
#!/usr/bin/env bash
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/npm_calls"
[ -z "$(cat "$FAKE/npm_rc")" ] || exit 1
EOF
cat > "$work/bin/timeout" <<'EOF'
#!/usr/bin/env bash
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/timeout_calls"
shift 3
exec "$@"
EOF
cat > "$work/bin/devin" <<'EOF'
#!/usr/bin/env bash
# The n-th call takes its exit code and stderr from the n-th line of $FAKE/devin_script, as
# "<rc>|<stderr>"; a "<rc>|<stderr>|<reply>" line also sets the reply.
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/devin_calls"
n=$(wc -l < "$FAKE/devin_calls")
cat > "$FAKE/devin_stdin.$n"
IFS='|' read -r rc err reply < <(sed -n "${n}p" "$FAKE/devin_script")
printf '%s' "${reply-}"
printf '%s\n' "$err" >&2
exit "$rc"
EOF
chmod +x "$work/bin/"*

# run_step [devin's answers, one "<rc>|<stderr>[|<reply>]" per line] [npm fails when non-empty]
run_step() {
  export FAKE="$work/fake"
  rm -rf "$FAKE" "$work/rt"; mkdir -p "$FAKE" "$work/rt/devin-review/home"
  : > "$FAKE/docker_calls"; : > "$FAKE/npm_calls"; : > "$FAKE/timeout_calls"; : > "$FAKE/devin_calls"
  printf '%s' "${1:-}" > "$FAKE/devin_script"
  printf '%s' "${2:-}" > "$FAKE/npm_rc"
  rc=0
  PATH="$work/bin:$PATH" RUNNER_TEMP="$work/rt" GITHUB_WORKSPACE=/work/space MODEL=swe-2-1-max DEVIN_VERSION=3000.17.27 \
    bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 <<< SENTINEL || rc=$?
  devin_n=$(wc -l < "$FAKE/devin_calls")
}
tab=$'\t'
home="$work/rt/devin-review/home"
msg='The model ended its turn without a response'

run_step $'0||[]\n'
check "one good attempt: exits 0 and Devin is called once" '[ "$rc" = 0 ] && [ "$devin_n" = 1 ]'
check "one good attempt: the reply is what Devin wrote to stdout" '[ "$(cat "$home/out/reply.md")" = "[]" ]'
prefix="run${tab}--rm${tab}--user${tab}$(id -u):$(id -g)${tab}-v${tab}/work/space:/repo:ro${tab}-v${tab}$home:/devin-home${tab}-e${tab}HOME=/devin-home${tab}-e${tab}XDG_CONFIG_HOME=/devin-home/.config${tab}-e${tab}XDG_DATA_HOME=/devin-home/.local/share${tab}-w${tab}/repo${tab}node:22@sha256:9e8b1147e80ab337b0f2f41bfac690fea276ca07260da6131096cee403152d63${tab}bash${tab}-c${tab}"
line=$(head -n 1 "$FAKE/docker_calls")
check "one good attempt: docker gets exactly the specified arguments before the command" '[ "${line:0:${#prefix}}" = "$prefix" ]'
check "one good attempt: the model and the version are the last arguments, after the script name" \
  'grep -q "${tab}bash${tab}swe-2-1-max${tab}3000.17.27${tab}\$" "$FAKE/docker_calls"'
check "one good attempt: no env file and no other variable is passed" \
  '[ "$(grep -o "${tab}-e${tab}" "$FAKE/docker_calls" | wc -l)" = 3 ] && ! grep -q -- "--env-file" "$FAKE/docker_calls"'
check "one good attempt: the CLI is installed at the given version" 'grep -qx "install${tab}-g${tab}devin@3000.17.27${tab}" "$FAKE/npm_calls"'
check "one good attempt: Devin gets exactly the specified arguments" \
  '[ "$(cat "$FAKE/devin_calls")" = "--process-model${tab}in-process${tab}-p${tab}--respect-workspace-trust${tab}false${tab}--model${tab}swe-2-1-max${tab}--prompt-file${tab}$home/prompt.md${tab}" ]'
check "one good attempt: each attempt is limited to 40 minutes" '[ "$(cat "$FAKE/timeout_calls" | head -n 1 | cut -f1-3)" = "-k${tab}30${tab}40m" ]'
check "one good attempt: Devin reads nothing from stdin" '[ ! -s "$FAKE/devin_stdin.1" ]'

run_step $'1|'"$msg"$'\n1|'"$msg"$'\n0||[{"third": 1}]\n'
check "empty replies twice, then a good one: three attempts, exits 0, the last reply is kept" \
  '[ "$rc" = 0 ] && [ "$devin_n" = 3 ] && [ "$(cat "$home/out/reply.md")" = "[{\"third\": 1}]" ]'

run_step $'1|'"$msg"$'\n1|'"$msg"$'\n1|'"$msg"$'\n0||[]\n'
check "three empty replies: exactly three attempts, then the step fails" '[ "$rc" = 1 ] && [ "$devin_n" = 3 ]'
check "three empty replies: the tail of stderr is in the log" 'grep -qF "$msg" "$work/step.out"'

run_step $'2|boom\n0||[]\n'
check "another failure: not retried, the step fails" '[ "$rc" = 2 ] && [ "$devin_n" = 1 ]'
check "another failure: the tail of stderr is in the log" 'grep -qx "boom" "$work/step.out"'

run_step $'124|\n0||[]\n'
check "a timeout (exit 124): not retried, the step fails" '[ "$rc" = 124 ] && [ "$devin_n" = 1 ]'

run_step $'0||[]\n' fail
check "npm install fails: Devin is not run and the step fails" '[ "$rc" = 1 ] && [ "$devin_n" = 0 ]'

run_step $'0|'"$msg"$'|\n0||[]\n'
check "the message with exit 0 and an empty reply: retried" '[ "$rc" = 0 ] && [ "$devin_n" = 2 ]'

run_step $'0|'"$msg"$'|[]\n'
check "the message with exit 0 but a reply: not retried" '[ "$rc" = 0 ] && [ "$devin_n" = 1 ]'

finish
