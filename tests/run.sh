#!/usr/bin/env bash
# Runs the "Run Devin" step of review.yml with a fake docker, which runs the script handed to the
# container on this machine with the container's /devin-home mapped to the real mount source,
# and fake npm, timeout, devin, chown and id. Nothing here starts a container or calls Devin.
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
cat > "$work/bin/chown" <<'EOF'
#!/usr/bin/env bash
{ printf '%s\t' "$@"; printf '\n'; } >> "$FAKE/chown_calls"
EOF
cat > "$work/bin/id" <<'EOF'
#!/usr/bin/env bash
case "$1" in -u) echo 4242 ;; -g) echo 4343 ;; *) exit 99 ;; esac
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
  : > "$FAKE/docker_calls"; : > "$FAKE/npm_calls"; : > "$FAKE/timeout_calls"; : > "$FAKE/devin_calls"; : > "$FAKE/chown_calls"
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
# chowned: the home was handed back exactly once, to the uid and gid the outer step read.
chowned() { [ "$(cat "$FAKE/chown_calls")" = "-R${tab}4242:4343${tab}$home${tab}" ]; }

run_step $'0||[]\n'
check "one good attempt: exits 0 and Devin is called once" '[ "$rc" = 0 ] && [ "$devin_n" = 1 ]'
check "one good attempt: the reply is what Devin wrote to stdout" '[ "$(cat "$home/out/reply.md")" = "[]" ]'
prefix="run${tab}--rm${tab}-v${tab}$work/rt/devin-review/repo:/repo:ro${tab}-v${tab}$home:/devin-home${tab}-e${tab}HOME=/devin-home${tab}-e${tab}XDG_CONFIG_HOME=/devin-home/.config${tab}-e${tab}XDG_DATA_HOME=/devin-home/.local/share${tab}-w${tab}/repo${tab}node:22@sha256:9e8b1147e80ab337b0f2f41bfac690fea276ca07260da6131096cee403152d63${tab}bash${tab}-c${tab}"
line=$(head -n 1 "$FAKE/docker_calls")
check "one good attempt: docker gets exactly the specified arguments before the command" '[ "${line:0:${#prefix}}" = "$prefix" ]'
check "one good attempt: the container runs as root and the repository mount is the export, not the workspace" \
  '! grep -q -- "--user" "$FAKE/docker_calls" && ! grep -qF "/work/space" "$FAKE/docker_calls"'
check "one good attempt: the model, the version, the runner uid and gid are the last arguments, after the script name" \
  'grep -q "${tab}bash${tab}swe-2-1-max${tab}3000.17.27${tab}4242${tab}4343${tab}\$" "$FAKE/docker_calls"'
check "one good attempt: no env file and no other variable is passed" \
  '[ "$(grep -o "${tab}-e${tab}" "$FAKE/docker_calls" | wc -l)" = 3 ] && ! grep -q -- "--env-file" "$FAKE/docker_calls"'
check "one good attempt: the CLI is installed at the given version" 'grep -qx "install${tab}-g${tab}devin@3000.17.27${tab}" "$FAKE/npm_calls"'
check "one good attempt: Devin gets exactly the specified arguments" \
  '[ "$(cat "$FAKE/devin_calls")" = "--process-model${tab}in-process${tab}-p${tab}--respect-workspace-trust${tab}false${tab}--model${tab}swe-2-1-max${tab}--prompt-file${tab}$home/prompt.md${tab}" ]'
check "one good attempt: each attempt is limited to 40 minutes" '[ "$(cat "$FAKE/timeout_calls" | head -n 1 | cut -f1-3)" = "-k${tab}30${tab}40m" ]'
check "one good attempt: Devin reads nothing from stdin" '[ ! -s "$FAKE/devin_stdin.1" ]'
check "one good attempt: the home is handed back to the runner's uid and gid" 'chowned'
printf '%s\n' '--- attempt 1 exit 0' '' > "$work/expected.err"
check "one good attempt: stderr.log holds the attempt's header and its stderr" 'cmp -s "$home/out/stderr.log" "$work/expected.err"'

run_step $'1|'"$msg"$'\n1|'"$msg"$'\n0||[{"third": 1}]\n'
check "empty replies twice, then a good one: three attempts, exits 0, the last reply is kept" \
  '[ "$rc" = 0 ] && [ "$devin_n" = 3 ] && [ "$(cat "$home/out/reply.md")" = "[{\"third\": 1}]" ]'
printf '%s\n' '--- attempt 1 exit 1' "$msg" '--- attempt 2 exit 1' "$msg" '--- attempt 3 exit 0' '' > "$work/expected.err"
check "empty replies twice, then a good one: stderr.log keeps every attempt under its header" 'cmp -s "$home/out/stderr.log" "$work/expected.err"'
check "empty replies twice, then a good one: the home is handed back once" 'chowned'

run_step $'1|'"$msg"$'\n1|'"$msg"$'\n1|'"$msg"$'\n0||[]\n'
check "three empty replies: exactly three attempts, then the step fails with Devin's exit code" '[ "$rc" = 1 ] && [ "$devin_n" = 3 ]'
check "three empty replies: the tail of stderr is in the log" 'grep -qF "$msg" "$work/step.out"'
check "three empty replies: the error says there was no reply after 3 attempts" 'grep -qx "::error::Devin ended without a reply after 3 attempts" "$work/step.out"'
check "three empty replies: the home is handed back" 'chowned'

run_step $'0|'"$msg"$'\n0|'"$msg"$'\n0|'"$msg"$'\n0||[]\n'
check "empty replies with exit 0 on every attempt: three attempts, then the step fails instead of exiting 0" '[ "$rc" = 1 ] && [ "$devin_n" = 3 ]'
check "empty replies with exit 0 on every attempt: the error says there was no reply after 3 attempts" 'grep -qx "::error::Devin ended without a reply after 3 attempts" "$work/step.out"'

run_step $'0|\n0||[]\n'
check "an empty reply with exit 0 and no known message: not retried, the step fails" '[ "$rc" = 1 ] && [ "$devin_n" = 1 ]'
check "an empty reply with exit 0 and no known message: the error says there was no reply after 1 attempts" 'grep -qx "::error::Devin ended without a reply after 1 attempts" "$work/step.out"'

run_step $'0|Error: Authentication failed: that API key was rejected by the Windsurf API server: Service key has expired\n0||[]\n'
check "a revoked key with exit 0: not retried, the step fails and names the key" \
  '[ "$rc" = 1 ] && [ "$devin_n" = 1 ] && grep -qx "::error::Devin refused the key in DEVIN_API_KEY: revoked, expired or not a Devin personal access token" "$work/step.out" && ! grep -q "without a reply" "$work/step.out"'

run_step $'1|Model list unavailable (could not fetch model configs from server)\n0||[]\n'
check "an unknown key with exit 1: not retried, the step fails with 1 and names the key" \
  '[ "$rc" = 1 ] && [ "$devin_n" = 1 ] && grep -qx "::error::Devin refused the key in DEVIN_API_KEY: revoked, expired or not a Devin personal access token" "$work/step.out"'

run_step $'2|boom\n0||[]\n'
check "another failure: not retried, the step fails with Devin's exit code" '[ "$rc" = 2 ] && [ "$devin_n" = 1 ]'
check "another failure: the tail of stderr is in the log" 'grep -qx "boom" "$work/step.out"'
check "another failure: the home is handed back" 'chowned'

run_step $'1|'"$msg"$'\n1|boom\n0||[]\n'
check "the message only in an earlier attempt: the second failure is not retried" '[ "$rc" = 1 ] && [ "$devin_n" = 2 ]'
printf '%s\n' '--- attempt 1 exit 1' "$msg" '--- attempt 2 exit 1' 'boom' > "$work/expected.err"
check "the message only in an earlier attempt: stderr.log keeps both attempts" 'cmp -s "$home/out/stderr.log" "$work/expected.err"'

run_step $'124|'"$msg"$'\n0||[]\n'
check "a timeout (exit 124) with the message in stderr: not retried, the step fails with 124" '[ "$rc" = 124 ] && [ "$devin_n" = 1 ]'
check "a timeout (exit 124) with the message in stderr: the home is handed back" 'chowned'

run_step $'124|\n0||[]\n'
check "a timeout (exit 124): not retried, the step fails" '[ "$rc" = 124 ] && [ "$devin_n" = 1 ]'

run_step $'0||[]\n' fail
check "npm install fails: Devin is not run and the step fails" '[ "$rc" = 1 ] && [ "$devin_n" = 0 ]'
check "npm install fails: the home is still handed back" 'chowned'

run_step $'0|'"$msg"$'|\n0||[]\n'
check "the message with exit 0 and an empty reply: retried" '[ "$rc" = 0 ] && [ "$devin_n" = 2 ]'

run_step $'0|'"$msg"$'|[]\n'
check "the message with exit 0 but a reply: not retried" '[ "$rc" = 0 ] && [ "$devin_n" = 1 ]'

run_step $'0|Error: Authentication failed: x|[{"a": 1}]\n'
check "a reply and exit 0 with Authentication failed in stderr: exits 0, no error" '[ "$rc" = 0 ] && ! grep -q "::error::" "$work/step.out"'
run_step $'0|Model list unavailable|[{"a": 1}]\n'
check "a reply and exit 0 with Model list unavailable in stderr: exits 0, no error" '[ "$rc" = 0 ] && ! grep -q "::error::" "$work/step.out"'

run_step $'7|boom|partial\n'
check "exit 7 with a reply: fails with 7, the only error names the exit code" '[ "$rc" = 7 ] && [ "$(grep "::error::" "$work/step.out")" = "::error::Devin failed with exit code 7" ]'
run_step $'7|Authentication failed|partial\n'
check "exit 7 with a reply and a refused key: fails with 7 and names the key" \
  '[ "$rc" = 7 ] && grep -q "^::error::Devin refused the key in DEVIN_API_KEY" "$work/step.out"'

for code in 124 137; do
  ended="::error::Devin timed out after 40 minutes"
  [ "$code" = 124 ] || ended="::error::Devin was killed: it ignored the 40 minute timeout or ran out of memory"
  run_step "$code|$msg"$'\n0||[]\n'
  check "exit $code with the message and no reply: not retried, fails with $code and names why" \
    '[ "$rc" = "$code" ] && [ "$devin_n" = 1 ] && [ "$(grep "::error::" "$work/step.out")" = "$ended" ]'
  run_step "$code|Authentication failed|partial"
  check "exit $code with a reply and a refused key in stderr: fails with $code, the only error names why" \
    '[ "$rc" = "$code" ] && [ "$(grep "::error::" "$work/step.out")" = "$ended" ]'
done

finish
