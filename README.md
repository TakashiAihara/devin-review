# devin-review

A reusable GitHub Actions workflow that has the Devin CLI review each pull request and posts its findings in English as one pull request review, with a comment on each line it is about.

- It reviews pull requests only. A run started by anything else (a schedule, by hand, `pull_request_target`) reviews nothing and fails, so a caller left on another event is not a green run.
- The caller names the model; there is no default.
- Devin runs in a container that holds a read-only copy of the repository at the pull request's head, the diff with the title and description, and a home directory of the run's own. Its permission rules deny the tools listed under Security, including content search, and reading its own home directory.
- Files under `.devin/` are not given to the reviewer: Devin would honour that directory's configuration, which can add hooks and MCP servers that run with access to the Devin key. The copy is the tracked files without `.devin/`; the diff still shows a change to them.
- Each finding has a path, a line, a severity (`high`, `medium` or `low`), a title and a body. A finding on a path the head does not track is dropped, and the status comment counts the ones dropped.
- Every inline comment and review body starts with `**Devin**` and the model's name. The account that posts them is `github-actions[bot]`, which other workflows post as too.
- A finding on a line the diff shows becomes an inline comment. A finding on any other line is listed in the review's body, because GitHub refuses a whole review over one comment outside the diff. A run with no findings posts no review.
- If GitHub still refuses the inline comments, the findings go in the review's body instead, and their lines are not commented on inline again in that pull request.
- A body holds about 60000 characters. Findings that do not fit are left for the review of the next push, and the status comment counts them; a single finding longer than that is cut.
- One comment per pull request and model says what the last run did. Every run that gets as far as posting rewrites it; a run that fails earlier leaves it at the commit it names. It shows:
  - the model, the reviewed commit, and no findings or how many were posted and where
  - the findings of this run by severity, the ones already said included
  - how many of this model's inline comments nobody has resolved, as of that run. Resolving one later does not change the number until the next run
  - folded: the size of the diff, the tracked files Devin read, the time Devin ran, the tokens its calls used (left out when Devin did not record them for every call), the retries, a link to the run, and a row for each of the last 20 runs. The rows are kept in the comment itself, so deleting it starts them over
- Every push reviews the whole pull request again and cancels the review of the previous push. A finding is dropped when the same model already commented on that line (and the comment is not outdated), or listed that line in an earlier review's body and the line is still outside the diff. A different finding on the same line is dropped with it. Only what `github-actions[bot]` posted counts, and each model's reviews are told apart.
- A run in which Devin did not read all of the diff fails and posts nothing, and so does one whose reply is not the list of findings the prompt asks for. The check depends on how the default `devin-version` records a read and the lines it returned, so check it after changing that input.
- Drafts are reviewed too. Pull requests from forks, and runs started by a bot, are skipped: forks and Dependabot get no secrets, and a review of each push an automation makes would cost a Devin run.
- An `@name` in a finding gets a zero-width space after the `@`, so that it does not notify that person. That includes `@name` in code, so a copied `@types/node` carries the invisible character. An `@` after a letter or a digit (`name@version`) is left as it is.
- Devin's session database and logs are kept for 14 days as the run's artifact `devin-review-logs-<model>` (the model with every character outside letters, digits, `.`, `_` and `-` turned into `-`). The findings and the diff are kept for 7 days as `devin-review-findings-<model>`, for the job that posts them. If any of them contains the Devin key or the token of `OTEL_AUTHORIZATION`, or cannot be checked, they are deleted and the job fails.

Up to commit `9b9b4cc` this workflow reviewed a whole repository on a schedule and filed issues. That is not part of it any more.

## Use

1. Create a Devin personal access token and add it as the repository secret `DEVIN_API_PAT`. It carries your full permissions: create it with an expiry (see Security).
2. Add `.github/workflows/devin-review.yml`:

```yaml
name: devin-review

on:
  pull_request:
    types: [opened, synchronize, reopened]

permissions:
  contents: read

jobs:
  review:
    permissions:
      contents: read
      pull-requests: write
    uses: TakashiAihara/devin-review/.github/workflows/review.yml@main
    with:
      model: swe-2-flash-max
    secrets:
      DEVIN_API_PAT: ${{ secrets.DEVIN_API_PAT }}
```

The secret was called `DEVIN_API_KEY` before. A caller that passes only that name still works; when both are passed, `DEVIN_API_PAT` is used. To rename it, register `DEVIN_API_PAT` first, then change the caller.

If the repository had the scheduled `devin-review.yml` and it was disabled, GitHub keeps the file's workflow disabled after its content changes. Run `gh workflow enable devin-review.yml` once the new one is merged.

`@main` follows this repository, so a prompt change here reaches every caller at once. Pin a commit instead if you want to review each change before it runs.

| input | default | meaning |
| --- | --- | --- |
| `model` | none, required | Devin model name, passed to `devin --model` |
| `devin-version` | `3000.17.27` | version of the `devin` npm package installed in the container |
| `otel-logs-endpoint` | empty | OTLP/HTTP logs URL that receives Devin's log events (see Usage export) |
| `runner` | `ubuntu-latest` | label of the runner every job runs on (see Self-hosted runners) |

## Self-hosted runners

A private repository can run the reviews on a runner of its own, for example to save Actions minutes:

```yaml
    with:
      model: swe-2-flash-max
      runner: self-hosted
```

- Do not do this in a public repository. Anyone can open a pull request there, and GitHub advises against self-hosted runners for that reason. This workflow skips pull requests from forks, but the repository's other workflows may not.
- The input takes one label. The jobs of one run can land on different runners of that label, so every one of them needs the tools below. To pick one of several runners, give it a label of its own.
- The runner needs Linux, `git`, `jq`, `gh`, `python3` 3.10 or later with its `sqlite3` module, and Docker that the runner's user can reach. A repository with `.github/devin-review.yaml` needs `yq` too, the Go one by mikefarah. The first steps fail and name what is missing.
- The Docker daemon has to see the runner's own file system, since the repository and the diff are mounted from the runner's temporary directory. A runner that is itself a container using the host's Docker socket does not work unless that directory has the same path on the host.
- A review holds the runner while Devin works, mostly 5 to 10 minutes and up to 50. With one runner, the repository's other jobs wait for it.
- If another job left files of another user in the runner's checkout of the repository, as a job that runs in a container does, the workflow hands them to the runner's user first. When the runner itself died in the middle of a review, the next one removes the container and the files that were left.
- At the end of a run, cancelled ones included, the workflow removes its container and its files, the key among them. The `node:22` image stays on the host.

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
      DEVIN_API_PAT: ${{ secrets.DEVIN_API_PAT }}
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
- `reviews.path_instructions` has the shape of CodeRabbit's `reviews.path_instructions`. An entry is passed to the reviewer when its `path` glob matches at least one file the pull request changes. Each entry needs a `path` and `instructions` (at most 20000 characters).
- The file must have at least one of the two keys, so a misspelt key does not pass silently. A file that does not exist is fine: the review runs with the general prompt only.
- Globs are matched by git's `:(glob)` pathspec, not CodeRabbit's minimatch. Braces (`**/*.{ts,js}`), extglob (`+(a|b)`), and a leading `!` or `#` are not supported and fail the job; split or rewrite such an entry.
- The file is read from the pull request's base, so a pull request cannot change the instructions for its own review; a change takes effect once it is merged. The run log says how many path entries were read and which matched.

## Security

- Devin runs in a `node:22` container pinned by digest, as root in the container, with a copy of the repository mounted read-only at `/repo`, the diff and the description at `/pr`, and its home at `/devin-home`. The container gets no variable from the runner. Devin's permission rules cannot express "read only the repository", and its read tools are allowed everywhere by default; in the container the only things to read are the repository, the diff and the home, and a deny rule hides the home, which holds the key. The rule is matched on the resolved path: a symlink in the repository to the home, `/proc/self/root/devin-home` and `..` segments were refused too.
- The copy of the repository has no `.devin/`. With workspace trust off, Devin honours the repository's `.devin/config.json` (permissions, hooks, `read_config_from`) and `.devin/mcp_config.json` (MCP servers), and a hook or an MCP server runs as the user that can read the key.
- The reviewer reads files with `read` and finds them with `find_file_by_name`. `grep` is denied too: with devin 3000.17.27 a recursive grep started at `/` returned the contents of files under the home that `Read(/devin-home/**)` hides from `read` (measured). The deny list names the tools devin 3000.17.27 reported; anything not named is allowed, so a different `devin-version` needs this list checked again. It covers: `exec`, `edit`, `write`, `Fetch(https://*)`, `Fetch(http://*)`, `mcp__*`, `Read(/devin-home/**)`, `web_search`, `webfetch`, `browser_preview`, `read_page_content`, `run_subagent`, `read_subagent`, `add_workspace_directory`, `request_scope`, `mcp_call_tool`, `mcp_list_servers`, `mcp_list_tools`, `mcp_read_resource`, `notebook_edit`, `write_to_process`, `kill_shell`, `skill` and `grep`.
- Devin's own user configuration turns off `auto_update` (a new version would be installed in the background instead of the pinned one) and `subagents_enabled`, and does not load the configuration of other tools: `claude`, `cursor`, `windsurf`, `copilot`, `codex`, `kiro`, `opencode`, `zed`, `agents_standard` and `cloud`.
- The trimmed key is registered as a mask, so the job log shows it as `***`. So is the token of `OTEL_AUTHORIZATION`.
- The job that posts the review has only `contents: read` and `pull-requests: write` and does not get the Devin key.
- The text of a pull request can steer what the model writes. The reviewer can only read, and what it writes reaches the pull request as comments only.
- Before the logs, the findings and the diff are uploaded they are searched for the key and for the token of `OTEL_AUTHORIZATION` (also inside the binary session database). If it is found, or the search fails, they are deleted and the job fails without printing it.
- The key is a personal access token with your full permissions, not a scoped one. Create it with an expiry, and revoke it in Devin's settings if it leaks.

## Limits

- Free models appear to share one account-wide rate limit with your own Devin sessions (observed once): reviews can use up the limit your interactive sessions draw on, and the other way round. Reviews of different pull requests do not wait for each other.
- `swe-2-1-max` sometimes ends its turn with an empty reply. The run retries that once; any other failure fails the run at once, and so does a timeout. Each attempt is limited to 25 minutes. The stderr of every attempt is kept in `out/stderr.log` of the logs artifact, each under a line `--- attempt <n> exit <code>`. A non-empty reply with exit 0 is used whatever stderr says.
- A pull request that changes nothing fails, since there is nothing to review.
