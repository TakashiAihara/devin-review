#!/usr/bin/env bash
# Runs the "Check the inputs" step of review.yml with every combination of bad inputs.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Check the inputs"

# run_step <model> <secret> <max-issues> <devin-version> [otel-logs-endpoint] [OTEL_AUTHORIZATION]
run_step() {
  : > "$work/output"
  rc=0
  MODEL="$1" DEVIN_API_KEY="$2" MAX_ISSUES="$3" DEVIN_VERSION="$4" OTEL_LOGS_ENDPOINT="${5:-}" OTEL_AUTHORIZATION="${6:-}" GITHUB_OUTPUT="$work/output" \
    bash -eo pipefail "$work/step.sh" > "$work/step.out" 2>&1 || rc=$?
}
# rejects <name> <model> <secret> <max-issues> <devin-version> <text the error must contain>
rejects() {
  run_step "$2" "$3" "$4" "$5"
  want=$6
  check "$1: fails with an error annotation that says what is wrong" '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out" && grep -qF -- "$want" "$work/step.out"'
  check "$1: writes no slug" '! grep -q "^slug=" "$work/output"'
}

run_step swe-2-1-max SECRETVALUE 10 3000.17.27
check "good inputs: exit 0 and the slug is the model" '[ "$rc" = 0 ] && [ "$(cat "$work/output")" = "slug=swe-2-1-max" ]'

run_step 'a/b c:d' SECRETVALUE 0 0.0.1
check "a model with a slash, a space and a colon: every such character becomes a dash in the slug" '[ "$rc" = 0 ] && [ "$(cat "$work/output")" = "slug=a-b-c-d" ]'

run_step swe-2-1-max SECRETVALUE 250 12345.678.9
check "max-issues 250 and a long version: accepted" '[ "$rc" = 0 ]'

rejects "an empty model" '' SECRETVALUE 10 3000.17.27 "The model input is empty"
rejects "an empty secret" swe-2-1-max '' 10 3000.17.27 "DEVIN_API_KEY is empty"
run_step swe-2-1-max SECRETVALUE x 3000.17.27
check "a rejected input never prints the secret" '! grep -q "SECRETVALUE" "$work/step.out"'

for bad in ten -1 1.5 '' ' 10' '10 ' $'10\nx' 1e3; do
  rejects "max-issues '${bad//$'\n'/\\n}'" swe-2-1-max SECRETVALUE "$bad" 3000.17.27 "max-issues must be a whole number"
done

for bad in 1.2 v1.2.3 1.2.3-beta 1.2.3.4 '' latest '1.2.3; id' $'1.2.3\nx' '1.2.x' ' 1.2.3'; do
  rejects "devin-version '${bad//$'\n'/\\n}'" swe-2-1-max SECRETVALUE 10 "$bad" "devin-version must look like"
done

run_step swe-2-1-max SECRETVALUE 10 3000.17.27 https://otel.example.com/v1/logs $'Api-Token2 aB9._~+/=:-\r\n'
check "an https endpoint and a header value with a line break after it: accepted without a word" '[ "$rc" = 0 ] && [ ! -s "$work/step.out" ]'

# rejects_otel <name> <endpoint> <authorization> <text the error must contain>
rejects_otel() {
  run_step swe-2-1-max SECRETVALUE 10 3000.17.27 "$2" "$3"
  want=$4
  check "$1: fails, says what is wrong and prints no token" \
    '[ "$rc" = 1 ] && grep -q "^::error::" "$work/step.out" && grep -qF -- "$want" "$work/step.out" && ! grep -q "TOKENVALUE" "$work/step.out" && ! grep -q "^slug=" "$work/output"'
}
run_step swe-2-1-max SECRETVALUE 10 3000.17.27 '' 'Bearer TOKENVALUE'
check "an authorization without an endpoint: warns, goes on and prints no token" \
  '[ "$rc" = 0 ] && grep -q "^::warning::.*otel-logs-endpoint is empty" "$work/step.out" && ! grep -q "TOKENVALUE" "$work/step.out" && grep -q "^slug=" "$work/output"'
run_step swe-2-1-max SECRETVALUE 10 3000.17.27 '' $'\r\n'
check "neither of the two, the secret an empty line: no warning" '[ "$rc" = 0 ] && [ ! -s "$work/step.out" ]'
for url in 'https://user:TOKENVALUE@otel.example.com/v1/logs' 'https://otel.example.com/v1/logs?key=TOKENVALUE' 'https://otel.example.com/v1/logs#TOKENVALUE'; do
  rejects_otel "an endpoint that can carry a credential ($url)" "$url" 'Bearer x' "revoke any credential in it"
done
rejects_otel "an endpoint without an authorization" https://otel.example.com/v1/logs '' "the secret OTEL_AUTHORIZATION must hold"
rejects_otel "an http endpoint" http://otel.example.com/v1/logs 'Bearer TOKENVALUE' "otel-logs-endpoint must be"
rejects_otel "an endpoint with text before the scheme" 'xhttps://otel.example.com/v1/logs' 'Bearer TOKENVALUE' "otel-logs-endpoint must be"
rejects_otel "a scheme starting with a digit" https://otel.example.com/v1/logs '2Bearer TOKENVALUE' "the secret OTEL_AUTHORIZATION must hold"
rejects_otel "an endpoint with a space" 'https://otel.example.com/v1 /logs' 'Bearer TOKENVALUE' "otel-logs-endpoint must be"
for bad in TOKENVALUE 'Bearer ' 'Bearer  TOKENVALUE' 'Bearer TOKENVALUE ' 'Bearer TOKENVALUE x' 'Bearer TOKENVALUE"' ' Bearer TOKENVALUE'; do
  rejects_otel "authorization '$bad'" https://otel.example.com/v1/logs "$bad" "the secret OTEL_AUTHORIZATION must hold"
done

finish
