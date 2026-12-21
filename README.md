# devin-review

A reusable GitHub Actions workflow that has the Devin CLI read a whole repository and files each new finding as a GitHub issue, written in Japanese.

- It reviews the repository as it is at the latest commit of the default branch, not a pull request. A caller runs it on a schedule or by hand.
- The caller names the model; there is no default.
- Devin runs in a container that holds the repository (read-only) and a home directory of the run's own. Its permission rules deny running commands, editing and writing files, fetching URLs and MCP tools, and reading its own home directory.
- Each finding has a path, a line, a severity (`high`, `medium` or `low`), a title and a body. A finding on a path that is not a tracked file is dropped.
- Each finding becomes one issue with the label `devin-review`. The issue body ends with a marker holding a fingerprint of the path and the title; a finding whose fingerprint is already in an open or a closed issue with that label is not filed again.
- A run files at most `max-issues` issues, the `high` ones first. The rest wait for the next run.
- The run's summary says how many findings there were, how many were filed, skipped as already filed, and left over because of the limit.
- Devin's session database and logs are kept for 14 days as the run's artifact `devin-review-logs-<model>` (the model with every character outside letters, digits, `.`, `_` and `-` turned into `-`). If the bundle contains the Devin key, or cannot be checked, it is deleted and the job fails.
- The findings themselves are kept for 1 day as `devin-review-findings-<model>`, for the job that files the issues.

## Use

1. Create a Devin personal access token and add it as the repository secret `DEVIN_API_KEY`. It carries your full permissions: create it with an expiry (see Security).
2. Add a workflow, for example `.github/workflows/devin-review.yml`:

```yaml
name: devin-review

on:
  schedule:
    - cron: "17 3 * * 1"
  workflow_dispatch:

permissions:
  contents: read

jobs:
  review:
    permissions:
      contents: read
      issues: write
    uses: TakashiAihara/devin-review/.github/workflows/review.yml@main
    with:
      model: swe-2-1-max
    secrets:
      DEVIN_API_KEY: ${{ secrets.DEVIN_API_KEY }}
```

`@main` follows this repository, so a prompt change here reaches every caller at once. Pin a commit instead if you want to review each change before it runs.

`model` is required and has no default. The workflow runs only on the default branch of the calling repository; a run started on another branch is skipped.

| input | default | meaning |
| --- | --- | --- |
| `model` | none, required | Devin model name, passed to `devin --model` |
| `devin-version` | `3000.17.27` | version of the `devin` npm package installed in the container |
| `max-issues` | `10` | most issues one run files |

## Review instructions

To give the reviewer guidance, add `.github/devin-review.yaml`:

```yaml
reviews:
  instructions: |
    Point out a try/catch that swallows an error.
  path_instructions:
    - path: "**/*.ts"
      instructions: |
        Check that every promise is awaited or returned.
    - path: ".github/workflows/**"
      instructions: |
        Check that third-party actions are pinned to a commit SHA.
```

- `reviews.instructions` is a string of at most 20000 characters. It comes first in the prompt.
- `reviews.path_instructions` has the shape of CodeRabbit's `reviews.path_instructions`. An entry is passed to the reviewer when its `path` glob matches at least one tracked file. Each entry needs a `path` and `instructions` (at most 20000 characters).
- The file must have at least one of the two keys, so a misspelt key does not pass silently. A file that does not exist is fine: the review runs with the general prompt only.
- Globs are matched by git's `:(glob)` pathspec, not CodeRabbit's minimatch. Braces (`**/*.{ts,js}`), extglob (`+(a|b)`), and a leading `!` or `#` are not supported and fail the job; split or rewrite such an entry.
- The file is read from the default branch the review runs on, so a change takes effect once it is merged. The run log says how many path entries were read and which matched.

## Serialization

Runs for one repository and one model wait for each other: they share one rate limit, and a queued run is never cancelled by a newer one. GitHub's concurrency is per repository, so runs in different repositories do not wait for each other; spread the cron times across your repositories.

## Security

- Devin runs in a `node:22` container pinned by digest, with the checkout mounted read-only at `/repo` and its home at `/devin-home`. The container gets no variable from the runner. Devin's permission rules cannot express "read only the repository", and its read tools are allowed everywhere by default; in the container the only things to read are the repository and the home, and a deny rule hides the home, which holds the key.
- `deny` covers `exec`, `edit`, `write`, `Fetch(https://*)`, `Fetch(http://*)`, `mcp__*` and `Read(/devin-home/**)`. Devin does not load the configuration of other tools (`claude`, `cursor`, `windsurf`, `copilot`, `codex`, `kiro`, `opencode`, `zed`).
- The job that files issues has only `contents: read` and `issues: write` and does not get the Devin key.
- Before the logs are uploaded they are searched for the key (also inside the binary session database). If it is found, or the search fails, they are deleted and the job fails without printing the key.
- The key is a personal access token with your full permissions, not a scoped one. Create it with an expiry, and revoke it in Devin's settings if it leaks.

## Limits

- Free models appear to share one account-wide rate limit with your own Devin sessions (observed once): a review run can use up the limit your interactive sessions draw on, and the other way round.
- `swe-2-1-max` sometimes ends its turn with an empty reply. The run retries it, up to 3 attempts in total; any other failure fails the run at once. Each attempt is limited to 40 minutes.
- One review can take 20-40 minutes.
