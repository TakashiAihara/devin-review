# devin-review

A reusable GitHub Actions workflow that has the Devin CLI read a whole repository and files each new finding as a GitHub issue, written in Japanese.

- It reviews the repository as it is at the latest commit of the default branch, not a pull request. A caller runs it on a schedule or by hand.
- The caller names the model; there is no default.
- Devin runs in a container that holds a read-only copy of the repository and a home directory of the run's own. Its permission rules deny the tools listed under Security, including content search, and reading its own home directory.
- Files under `.devin/` are not given to the reviewer: Devin would honour that directory's configuration, which can add hooks and MCP servers that run with access to the Devin key. The copy of the repository is the tracked files without `.devin/`.
- Each finding has a path, a line, a severity (`high`, `medium` or `low`), a title and a body. A finding on a path that is not a tracked file is dropped.
- Each finding becomes one issue with the label `devin-review`. The issue body ends with a marker holding a fingerprint of the path and the title; a finding whose fingerprint is already in an open or a closed issue with that label is not filed again.
- A run files at most `max-issues` issues, the `high` ones first. Findings over the limit are not kept anywhere: the next run reviews again and may report them again.
- The workflow never closes an issue. A closed issue keeps its fingerprint, so the same path and title are not filed again; to have a finding reported anew, remove the `devin-review` label from the issue (the next run's prompt also lists every labelled issue as already reported, so removing only the marker is not enough).
- The run's summary says how many findings there were, how many were filed, skipped as already filed, and left over because of the limit.
- The summary also says how many of the tracked files Devin read, from its session database (the last attempt's session); if it read none, the run fails and files nothing. The count depends on how the default `devin-version` records a read, so check it after changing that input.
- An `@name` in a finding's body gets a zero-width space after the `@`, so that it does not notify that person. That includes `@name` in code, so a copied `@types/node` carries the invisible character. An `@` after a letter or a digit (`name@version`) is left as it is.
- A body that would exceed GitHub's 65536 characters has the model's text cut and ends with `(以下省略)`; the lines the workflow adds are kept.
- Devin's session database and logs are kept for 14 days as the run's artifact `devin-review-logs-<model>` (the model with every character outside letters, digits, `.`, `_` and `-` turned into `-`). If the bundle contains the Devin key or the token of `OTEL_AUTHORIZATION`, or cannot be checked, it is deleted and the job fails.
- The findings themselves are kept for 7 days as `devin-review-findings-<model>`, for the job that files the issues. They are checked like the logs, and not uploaded if they hold either.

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
      model: swe-2-flash-max
    secrets:
      DEVIN_API_KEY: ${{ secrets.DEVIN_API_KEY }}
```

The review job lists the issues already filed (`issues: read`) and the job that files them writes (`issues: write`). Granting `issues: write` to the calling job, as above, covers both.

`@main` follows this repository, so a prompt change here reaches every caller at once. Pin a commit instead if you want to review each change before it runs.

`model` is required and has no default. The workflow runs only on the default branch of the calling repository; a run started on another branch is skipped.

| input | default | meaning |
| --- | --- | --- |
| `model` | none, required | Devin model name, passed to `devin --model` |
| `devin-version` | `3000.17.27` | version of the `devin` npm package installed in the container |
| `max-issues` | `10` | most issues one run files |
| `otel-logs-endpoint` | empty | OTLP/HTTP logs URL that receives Devin's log events (see Usage export) |

## Usage export

Devin can send its OpenTelemetry log events to an OTLP/HTTP endpoint of yours, for example to add up model requests, token counts and durations per repository. Nothing is sent unless you set it up:

1. Add the repository secret `OTEL_AUTHORIZATION`: the whole `Authorization` header value, for example `Bearer <token>`. A token that can only write is enough.
2. Add the repository variable `OTEL_LOGS_ENDPOINT`: the full URL, path included, for example `https://otel.example.com/v1/logs`. Devin appends nothing to it.
3. Pass both in the calling workflow:

```yaml
    with:
      model: swe-2-flash-max
      otel-logs-endpoint: ${{ vars.OTEL_LOGS_ENDPOINT }}
    secrets:
      DEVIN_API_KEY: ${{ secrets.DEVIN_API_KEY }}
      OTEL_AUTHORIZATION: ${{ secrets.OTEL_AUTHORIZATION }}
```

- What is sent: every log event Devin has, not only the one per model request (`api_request`: model, token counts, duration). The others include session start and end, tool decisions and results, and errors. They hold tool names, lengths and, for an error, its message.
- Devin adds attributes of its own to every event, among them `user.id` (the owner of the key), its version, the OS and the time zone. The workflow adds `place=actions` and `repo=<owner>/<name>`.
- What is not sent: the text of prompts and replies, and tool arguments and results (an error message that quotes one is the exception; no error was seen in the check below). The workflow turns that logging off; Devin has it on by default. Checked with devin 3000.17.27 by receiving the requests of a run that read a marked file: with the logging off no mark was in them, with Devin's defaults the marks of the prompt, the file, its name and the reply were. Check it again before you change `devin-version`.
- The URL is printed in the run log, which anyone can read in a public repository, so it must not hold a credential. It must start with `https://`, and a user name, a query or a fragment in it is refused, but only after the log has shown it: revoke a credential refused that way. A token in the path is not detected.
- The requests carry `User-Agent: devin-review`; Devin itself sends none, which a bot filter in front of the receiver may refuse.
- Only an `Authorization` header can be sent for authentication, with a scheme and a token of `A-Z a-z 0-9 . _ ~ + / = : -`.
- With the endpoint set and the secret missing or malformed, the run fails at its first step. With only the secret set it warns and sends nothing.
- A receiver that refuses the requests, cannot be reached or never answers does not fail the review, and Devin 3000.17.27 writes nothing about it to the run log. Watch for missing events on the receiving side.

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

- `reviews.instructions` is a string of at most 20000 characters. It comes first in the prompt. An empty or whitespace-only string counts as not given.
- `reviews.path_instructions` has the shape of CodeRabbit's `reviews.path_instructions`. An entry is passed to the reviewer when its `path` glob matches at least one tracked file. Each entry needs a `path` and `instructions` (at most 20000 characters).
- The file must have at least one of the two keys, so a misspelt key does not pass silently. A file that does not exist is fine: the review runs with the general prompt only.
- Globs are matched by git's `:(glob)` pathspec, not CodeRabbit's minimatch. Braces (`**/*.{ts,js}`), extglob (`+(a|b)`), and a leading `!` or `#` are not supported and fail the job; split or rewrite such an entry.
- The file is read from the default branch the review runs on, so a change takes effect once it is merged. The run log says how many path entries were read and which matched.

## Duplicates

The fingerprint is made of the path and the title, and the title is written by the model, so a finding that a later run words differently gets another fingerprint and can be filed again. To lower that, the prompt of each run ends with a section listing the issues already filed with the label `devin-review` (open and closed, the newest 300), each as `- <state> <path>: <title>`, and tells the model not to report them again even in other words. It lowers the number of duplicates; it does not remove them. If the list cannot be read, the run fails rather than review without it.

## Serialization

Runs of one repository and one model run one at a time. Up to 100 more wait for their turn (`queue: max`); with GitHub's default queue a newer waiting run would replace the one already waiting. Runs of different models do not wait for each other in the review, but their runs that file issues do: they file one at a time, so that one does not miss the other's fingerprints. Concurrency is per repository, so runs in different repositories do not wait for each other at all; spread the cron times across your repositories.

`max-issues`, `devin-version` and the usage export settings are checked before the review starts: `max-issues` must be a whole number and `devin-version` three numbers separated by dots.

## Security

- Devin runs in a `node:22` container pinned by digest, as root in the container, with a copy of the repository mounted read-only at `/repo` and its home at `/devin-home`. The container gets no variable from the runner. Devin's permission rules cannot express "read only the repository", and its read tools are allowed everywhere by default; in the container the only things to read are the repository and the home, and a deny rule hides the home, which holds the key. The rule is matched on the resolved path: a symlink in the repository to the home, `/proc/self/root/devin-home` and `..` segments were refused too.
- The copy of the repository has no `.devin/`. With workspace trust off, Devin honours the repository's `.devin/config.json` (permissions, hooks, `read_config_from`) and `.devin/mcp_config.json` (MCP servers), and a hook or an MCP server runs as the user that can read the key.
- The reviewer reads files with `read` and finds them with `find_file_by_name`. `grep` is denied too: with devin 3000.17.27 a recursive grep started at `/` returned the contents of files under the home that `Read(/devin-home/**)` hides from `read` (measured). The deny list names the tools devin 3000.17.27 reported; anything not named is allowed, so a different `devin-version` needs this list checked again. It covers: `exec`, `edit`, `write`, `Fetch(https://*)`, `Fetch(http://*)`, `mcp__*`, `Read(/devin-home/**)`, `web_search`, `webfetch`, `browser_preview`, `read_page_content`, `run_subagent`, `read_subagent`, `add_workspace_directory`, `request_scope`, `mcp_call_tool`, `mcp_list_servers`, `mcp_list_tools`, `mcp_read_resource`, `notebook_edit`, `write_to_process`, `kill_shell`, `skill` and `grep`.
- Devin's own user configuration turns off `auto_update` (a new version would be installed in the background instead of the pinned one) and `subagents_enabled`, and does not load the configuration of other tools: `claude`, `cursor`, `windsurf`, `copilot`, `codex`, `kiro`, `opencode`, `zed`, `agents_standard` and `cloud`.
- The trimmed key is registered as a mask, so the job log shows it as `***`. So is the token of `OTEL_AUTHORIZATION`.
- The job that files issues has only `contents: read` and `issues: write` and does not get the Devin key.
- Before the logs and the findings are uploaded they are searched for the key and for the token of `OTEL_AUTHORIZATION` (also inside the binary session database). If it is found, or the search fails, they are deleted and the job fails without printing it.
- The key is a personal access token with your full permissions, not a scoped one. Create it with an expiry, and revoke it in Devin's settings if it leaks.

## Limits

- Free models appear to share one account-wide rate limit with your own Devin sessions (observed once): a review run can use up the limit your interactive sessions draw on, and the other way round.
- `swe-2-1-max` sometimes ends its turn with an empty reply. The run retries it, up to 3 attempts in total; any other failure fails the run at once, and so does a timeout. Each attempt is limited to 40 minutes. The stderr of every attempt is kept in `out/stderr.log` of the logs artifact, each under a line `--- attempt <n> exit <code>`. A run that ends without a reply fails with `Devin ended without a reply after <n> attempts`, and one that timed out says so. A non-empty reply with exit 0 is used whatever stderr says.
- One review can take 20-40 minutes.
