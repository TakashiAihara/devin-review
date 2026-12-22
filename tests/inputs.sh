#!/usr/bin/env bash
# Runs the "Check the inputs" step of review.yml with every combination of bad inputs.
set -euo pipefail

. "$(dirname "$0")/lib.sh"
extract review "Check the inputs"

# run_step <model> <secret> <max-issues> <devin-version>
run_step() {
  : > "$work/output"
  rc=0
  MODEL="$1" DEVIN_API_KEY="$2" MAX_ISSUES="$3" DEVIN_VERSION="$4" GITHUB_OUTPUT="$work/output" \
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

finish
