#!/usr/bin/env bash
# Checks what no step script shows: the jobs' concurrency and permissions, how the workflow's
# expressions reach the steps, and the files around the workflow.
set -euo pipefail

. "$(dirname "$0")/lib.sh"

wf="$root/.github/workflows/review.yml"
y() { yq "$1" "$wf"; }

check "review job: a push cancels the review of the same pull request and model" \
  '[ "$(y ".jobs.review.concurrency.group")" = "devin-review-\${{ github.repository }}-\${{ github.event.pull_request.number }}-\${{ inputs.model }}" ] && [ "$(y ".jobs.review.concurrency.cancel-in-progress")" = true ]'
check "post job: posts for one pull request and model wait for each other, and none is cancelled" \
  '[ "$(y ".jobs.post.concurrency.group")" = "devin-review-post-\${{ github.repository }}-\${{ github.event.pull_request.number }}-\${{ inputs.model }}" ] && [ "$(y ".jobs.post.concurrency.cancel-in-progress")" = false ]'
check "review job: contents read, nothing else" '[ "$(y ".jobs.review.permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")")" = "contents=read" ]'
check "post job: contents read and pull-requests write, nothing else" '[ "$(y ".jobs.post.permissions | to_entries | map(.key + \"=\" + .value) | join(\",\")")" = "contents=read,pull-requests=write" ]'
check "review job: only a pull request from this repository that no bot started" \
  '[ "$(y ".jobs.review.if" | tr "\n" " " | tr -s " ")" = "github.event_name == '"'"'pull_request'"'"' && github.event.pull_request.head.repo.full_name == github.repository && !endsWith(github.actor, '"'"'[bot]'"'"') " ]'
for job in event review post; do
  check "$job job: runs on the runner the caller names" '[ "$(y ".jobs.$job.runs-on")" = "\${{ inputs.runner }}" ]'
done
check "runner: a caller that names none gets ubuntu-latest" '[ "$(y ".on.workflow_call.inputs.runner.default")" = ubuntu-latest ]'
if_of() { y ".jobs.review.steps[] | select(.name == \"$1\") | .if"; }
check "a cancelled or failed run still stops its container and removes its files" \
  '[ "$(if_of "Stop the container")" = "always() && steps.devin.conclusion != '"'"'skipped'"'"'" ] && [ "$(if_of "Remove the files of this run")" = "always()" ]'
check "review job: the files are removed last, after the uploads" '[ "$(y ".jobs.review.steps[-1].name")" = "Remove the files of this run" ]'
check "the containers that hand files back are the image Devin ran in" '[ "$(grep -o "node:22@sha256:[0-9a-f]*" "$wf" | sort | uniq -c | sed "s/^ *//" | cut -d" " -f1)" = 3 ]'
check "post job: no secret reaches it" '! y ".jobs.post" | grep -q "secrets\."'
check "event job: any event but a pull request fails the run, with no permission and no secret" \
  '[ "$(y ".jobs.event.if")" = "github.event_name != '"'"'pull_request'"'"'" ] && [ "$(y ".jobs.event.permissions | length")" = 0 ] && ! y ".jobs.event" | grep -q "secrets\." && y ".jobs.event.steps[0].run" | grep -q "^exit 1$"'

env_of() { y ".jobs.$1.steps[] | select(.name == \"$2\") | .env.$3"; }
check "Check the inputs: gets devin-version through env" '[ "$(env_of review "Check the inputs" DEVIN_VERSION)" = "\${{ inputs.devin-version }}" ]'
for step in "Write the diff and check out the head" "Write the review instructions"; do
  check "$step: gets the base and the head of the event through env" \
    '[ "$(env_of review "$step" BASE_SHA)" = "\${{ github.event.pull_request.base.sha }}" ] && [ "$(env_of review "$step" HEAD_SHA)" = "\${{ github.event.pull_request.head.sha }}" ]'
done
check "Post the review: gets the head, the pull request and the model through env" \
  '[ "$(env_of post "Post the review" HEAD_SHA)" = "\${{ github.event.pull_request.head.sha }}" ] && [ "$(env_of post "Post the review" PR)" = "\${{ github.event.pull_request.number }}" ] && [ "$(env_of post "Post the review" MODEL)" = "\${{ inputs.model }}" ]'

for step in "Check the inputs" "Write the Devin home" "Collect the logs"; do
  check "$step: gets both secrets through env, the Devin token under its old name when the new one is empty" \
    '[ "$(env_of review "$step" DEVIN_API_PAT)" = "\${{ secrets.DEVIN_API_PAT || secrets.DEVIN_API_KEY }}" ] && [ "$(env_of review "$step" OTEL_AUTHORIZATION)" = "\${{ secrets.OTEL_AUTHORIZATION }}" ]'
done
for step in "Check the inputs" "Write the Devin home" "Collect the logs"; do
  check "$step: gets the endpoint through env" '[ "$(env_of review "$step" OTEL_LOGS_ENDPOINT)" = "\${{ inputs.otel-logs-endpoint }}" ]'
done
check "Write the Devin home: gets the repository through env" '[ "$(env_of review "Write the Devin home" REPO)" = "\${{ github.repository }}" ]'

check "the call accepts the Devin token under both names and requires neither" \
  '[ "$(y ".on.workflow_call.secrets.DEVIN_API_PAT.required")" = false ] && [ "$(y ".on.workflow_call.secrets.DEVIN_API_KEY.required")" = false ]'
check "devin-review.yml: passes the Devin token registered under either name" \
  '[ "$(yq ".jobs.review.secrets.DEVIN_API_PAT" "$root/.github/workflows/devin-review.yml")" = "\${{ secrets.DEVIN_API_PAT || secrets.DEVIN_API_KEY }}" ]'

names=$(y '.jobs.review.steps[].name | select(. != null)' | tr '\n' ',')
check "review job: the head is checked out before the export, and the export is made before Devin runs" \
  '[ "$names" = "Check the inputs,Check the runner,Take the workspace back,Write the diff and check out the head,Write the review instructions,Write the Devin home,Export the repository,Run Devin,Stop the container,Check that the diff was read,Read the findings,Collect the logs,Remove the files of this run," ]'

# What the workflow posts is English; a word left in another language would show as a non-ASCII byte.
check "review.yml: ASCII only" '! LC_ALL=C grep -n "[^ -~	]" "$root/.github/workflows/review.yml"'
check "dependabot: updates GitHub Actions" '[ "$(yq ".updates[].\"package-ecosystem\"" "$root/.github/dependabot.yml")" = github-actions ]'
check "test.yml: the actionlint archive is checked against a checksum written in the workflow" \
  'grep -qF "ACTIONLINT_SHA256: 8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8" "$root/.github/workflows/test.yml" && ! grep -q "checksums.txt" "$root/.github/workflows/test.yml"'
check "test.yml: every test script runs" \
  '[ "$(ls "$root"/tests/*.sh | grep -v "/lib.sh$" | xargs -n1 basename | LC_ALL=C sort | tr "\n" " ")" = "$(grep -o "bash tests/[a-z]*.sh" "$root/.github/workflows/test.yml" | sed "s#bash tests/##" | LC_ALL=C sort | tr "\n" " ")" ]'

# lib.sh runs in a fresh bash that inherits the variables a runner exports.
left=$(RUNNER_TEMP=a GITHUB_WORKSPACE=b GITHUB_OUTPUT=c GITHUB_STEP_SUMMARY=d GITHUB_RUN_ID=i GITHUB_SERVER_URL=j DEVIN_API_PAT=e DEVIN_API_KEY=h OTEL_LOGS_ENDPOINT=f OTEL_AUTHORIZATION=g bash -c '. "$1"; echo "[${RUNNER_TEMP-}${GITHUB_WORKSPACE-}${GITHUB_OUTPUT-}${GITHUB_STEP_SUMMARY-}${GITHUB_RUN_ID-}${GITHUB_SERVER_URL-}${DEVIN_API_PAT-}${DEVIN_API_KEY-}${OTEL_LOGS_ENDPOINT-}${OTEL_AUTHORIZATION-}]"' _ "$root/tests/lib.sh")
check "lib.sh: the runner variables a parent exports are not inherited by the steps" '[ "$left" = "[]" ]'

finish
