#!/usr/bin/env bash
# Checks what no step script shows: the jobs' concurrency and permissions, how the workflow's
# expressions reach the steps, and the files around the workflow.
set -euo pipefail

. "$(dirname "$0")/lib.sh"

wf="$root/.github/workflows/review.yml"
y() { yq "$1" "$wf"; }

check "review job: runs of one repository and model queue, up to 100, and none is cancelled" \
  '[ "$(y ".jobs.review.concurrency.group")" = "devin-review-\${{ github.repository }}-\${{ inputs.model }}" ] && [ "$(y ".jobs.review.concurrency.cancel-in-progress")" = false ] && [ "$(y ".jobs.review.concurrency.queue")" = max ]'
check "issues job: all runs of one repository queue in one group, up to 100, and none is cancelled" \
  '[ "$(y ".jobs.issues.concurrency.group")" = "devin-review-issues-\${{ github.repository }}" ] && [ "$(y ".jobs.issues.concurrency.cancel-in-progress")" = false ] && [ "$(y ".jobs.issues.concurrency.queue")" = max ]'
check "review job: contents read and issues read, nothing else" '[ "$(y ".jobs.review.permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")")" = "contents=read,issues=read" ]'
check "issues job: contents read and issues write, nothing else" '[ "$(y ".jobs.issues.permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")")" = "contents=read,issues=write" ]'

env_of() { y ".jobs.$1.steps[] | select(.name == \"$2\") | .env.$3"; }
check "Check the inputs: gets max-issues and devin-version through env" \
  '[ "$(env_of review "Check the inputs" MAX_ISSUES)" = "\${{ inputs.max-issues }}" ] && [ "$(env_of review "Check the inputs" DEVIN_VERSION)" = "\${{ inputs.devin-version }}" ]'
check "List the reported issues: gets the token and the repository through env" \
  '[ "$(env_of review "List the reported issues" GH_TOKEN)" = "\${{ github.token }}" ] && [ "$(env_of review "List the reported issues" REPO)" = "\${{ github.repository }}" ]'
check "File the issues: gets the server URL of the running instance through env" '[ "$(env_of issues "File the issues" SERVER_URL)" = "\${{ github.server_url }}" ]'

for step in "Check the inputs" "Write the Devin home" "Collect the logs"; do
  check "$step: gets both secrets through env" \
    '[ "$(env_of review "$step" DEVIN_API_KEY)" = "\${{ secrets.DEVIN_API_KEY }}" ] && [ "$(env_of review "$step" OTEL_AUTHORIZATION)" = "\${{ secrets.OTEL_AUTHORIZATION }}" ]'
done
for step in "Check the inputs" "Write the Devin home" "Collect the logs"; do
  check "$step: gets the endpoint through env" '[ "$(env_of review "$step" OTEL_LOGS_ENDPOINT)" = "\${{ inputs.otel-logs-endpoint }}" ]'
done
check "Write the Devin home: gets the repository through env" '[ "$(env_of review "Write the Devin home" REPO)" = "\${{ github.repository }}" ]'

names=$(y '.jobs.review.steps[].name | select(. != null)' | tr '\n' ',')
check "review job: the repository is exported before Devin runs and the issues are listed before the home is written" \
  '[ "$names" = "Check the inputs,Write the review instructions,List the reported issues,Write the Devin home,Export the repository,Run Devin,Count the files read,Read the findings,Collect the logs," ]'

check "dependabot: updates GitHub Actions" '[ "$(yq ".updates[].\"package-ecosystem\"" "$root/.github/dependabot.yml")" = github-actions ]'
check "test.yml: the actionlint archive is checked against a checksum written in the workflow" \
  'grep -qF "ACTIONLINT_SHA256: 8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8" "$root/.github/workflows/test.yml" && ! grep -q "checksums.txt" "$root/.github/workflows/test.yml"'
check "test.yml: every test script runs" \
  '[ "$(ls "$root"/tests/*.sh | grep -v "/lib.sh$" | xargs -n1 basename | LC_ALL=C sort | tr "\n" " ")" = "$(grep -o "bash tests/[a-z]*.sh" "$root/.github/workflows/test.yml" | sed "s#bash tests/##" | LC_ALL=C sort | tr "\n" " ")" ]'

# lib.sh runs in a fresh bash that inherits the variables a runner exports.
left=$(RUNNER_TEMP=a GITHUB_WORKSPACE=b GITHUB_OUTPUT=c GITHUB_STEP_SUMMARY=d DEVIN_API_KEY=e OTEL_LOGS_ENDPOINT=f OTEL_AUTHORIZATION=g bash -c '. "$1"; echo "[${RUNNER_TEMP-}${GITHUB_WORKSPACE-}${GITHUB_OUTPUT-}${GITHUB_STEP_SUMMARY-}${DEVIN_API_KEY-}${OTEL_LOGS_ENDPOINT-}${OTEL_AUTHORIZATION-}]"' _ "$root/tests/lib.sh")
check "lib.sh: the runner variables a parent exports are not inherited by the steps" '[ "$left" = "[]" ]'

finish
