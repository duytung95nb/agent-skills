# swe-qe-story-loop reference

## Story file format the runner expects

Any markdown file whose name starts with the story id (`US-07-....md`). Two optional conventions are used if present:

- A metadata table of `| Field | Value |` rows (`Status`, `Gate`, `Coding`, `Depends on`). Read only when `preflight` is configured.
- `## <heading>` sections. The acceptance heading (default `Done when`) must exist, or preflight refuses: QE needs a checklist. `Coding prompt` and `Coding plan` are referenced by name in the SWE prompt.

Change heading names with `sections` in the config.

## `.story-loop.json`

All fields are optional. Unknown fields are rejected.

| Field | Default | Purpose |
| --- | --- | --- |
| `storiesDir` | none | Directory searched when the CLI argument is an id |
| `storyIdPattern` | `[A-Z]{1,6}-\d+` | Regex for ids in file names and dependency cells |
| `context` | `[]` | Files and notes both agents read first. Free text after the path is fine |
| `sections` | `Done when`, `Coding prompt`, `Coding plan` | Heading names |
| `preflight.allowedStatuses` | `[]` (any) | Statuses that may start (for example `Ready`, `In progress`) |
| `preflight.gateField` | none | Metadata row that must be empty or a dash |
| `preflight.codingField` | none | Metadata row; a value starting with `None` refuses the story |
| `preflight.dependsOnField` + `indexFile` | none | Each dependency id must have a Done row in the index table |
| `verifyCommands` | `[]` | Commands QE must run and report exit codes for. Empty means QE finds them |
| `qeChecks` | `[]` | Extra checks QE performs, one sentence each |
| `sweConstraints` | `[]` | Extra rules for the engineer. The built-in prompt already requires unit tests to pass after implementation |
| `finalizeInstructions` | set status Done | What SWE does after PASS. `{{storyFile}}`, `{{storyId}}` are replaced. Not run at the round limit |
| `finalizeChecks` | `[]` | Shell commands that must exit 0 after finalize. Not run at the round limit |
| `forbiddenContent` | `[]` | `{id, pattern, message, pathPattern?, excludePathPattern?}` regex rules over changed files, line by line |
| `secretScan` | `true` | Built-in key patterns plus `.env*` (not `.env.example`) and `*.pem` |
| `scrubEnv` | `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` | Documented for tests; Task subagents inherit this chat's environment |
| `maxRounds` | `3` | QE rounds. After the last FAIL, a PR is opened with remaining defects listed |
| `watchInterval` | `60` | Seconds between hang checks while a Task agent is running |
| `stallTimeout` | `180` | Seconds with no transcript, terminal, or worktree progress before a hang stop |
| `commandTimeout` | `600` | Seconds a workdir command may run without progress before it is treated as hung |
| `maxHangRetries` | `2` | Hang recoveries per spin. After that the driver stops |

## `.story-loop.agents.yaml`

Per-agent settings. Optional; `--agents <path>` reads another file. Unknown roles and fields are rejected.

| Field (under `agents.swe`, `.qe`, `.pr`, `.ci`) | Type | Purpose |
| --- | --- | --- |
| `model` | string | Task model id |
| `persona` | string | Who the agent is. Use `\|` for several lines |
| `instructions` | list | Extra rules for this agent |
| `context` | list | Extra files or notes this agent reads first |
| `skills` | list | Skill files this agent reads and follows |

Model precedence, highest first: `--swe-model` / `--qe-model` / `--pr-model` / `--ci-model`; then `--model` or `$STORY_LOOP_MODEL` (SWE and QE) or `$STORY_LOOP_PR_MODEL` (PR); then this file; then the built-in default. `--model` does not change the CI agent.

Models are fixed when a run starts and kept on `--resume`. Persona and lists are read again on every driver call, so pass the same `--agents` each time. They are added to the prompt ahead of the built-in rules, which take precedence: for example, QE stays read-only.

`sweConstraints` and `qeChecks` in `.story-loop.json` still apply. Put rules about the repository there, and settings about an agent here.

The file is parsed without a YAML library. Supported: nested mappings, lists of strings, plain or quoted strings, `|` and `>` blocks, comments. Flow collections (other than `[]`), anchors, and tags are errors. Quote any text that contains `: `.

## QE report

QE ends its reply with one fenced `json` block. The driver validates it and, if it is missing or invalid, asks the same QE agent once to restate it.

```json
{
  "storyId": "US-07",
  "verdict": "PASS | FAIL | BLOCKED_ON_GATE",
  "gateId": "only for BLOCKED_ON_GATE",
  "criteria": [{ "criterion": "...", "status": "pass | fail | unverifiable", "evidence": "..." }],
  "checksRun": [{ "command": "...", "exitCode": 0, "summary": "..." }],
  "defects": [
    {
      "id": "DEF-1",
      "severity": "blocker | major | minor",
      "source": "Done when",
      "file": "src/preload/index.ts",
      "line": 14,
      "observed": "...",
      "expected": "...",
      "repro": "..."
    }
  ]
}
```

The driver does not take `PASS` on faith. It counts as a pass only if there is no failed criterion, no `checksRun` entry with a non-zero exit code, no blocker or major defect, and no static-check defect. `unverifiable` criteria do not block a pass; they are printed and must be reported to the user.

Minor defects never loop back to the SWE.

## PR report

The PR agent ends with one fenced `json` block.

```json
{
  "status": "created | existing | failed",
  "url": "https://github.com/owner/repo/pull/12",
  "title": "...",
  "error": "only for failed"
}
```

`created` and `existing` require `url`. `failed` fails the run (exit 2) even if the rest of the loop finished; `--resume` retries only the PR phase.

## CI report

The CI agent ends with one fenced `json` block. The driver validates it and, if it is missing or invalid, asks the same CI agent once to restate it.

```json
{
  "storyId": "US-07",
  "verdict": "PASS | FAIL",
  "prUrl": "https://github.com/owner/repo/pull/12",
  "checks": [{ "name": "test (macos-15)", "status": "pass | fail | pending | skipped", "url": "..." }],
  "failures": [
    {
      "name": "test (windows-latest)",
      "conclusion": "failure",
      "logExcerpt": "the failing assertion or error",
      "likelyCause": "...",
      "file": "optional",
      "line": 1
    }
  ]
}
```

PASS requires at least one check, every check `pass` or `skipped`, and an empty `failures` list. FAIL requires at least one failure. Each failure becomes a blocker defect for SWE. The driver fingerprints tracked files and fails the round if CI edited any.

CI runs after every opened pull request, including a round-limit PR. After a QE PASS, a CI fix is pushed, then QE runs again before merge. After a round-limit PR, a CI fix is pushed and CI is checked again without another QE round. CI fix rounds are capped by `maxRounds`.

## Merge

Runs only when QE passed, CI passed, a PR was opened, and `--no-merge` was not given. `scripts/merge.py` polls `gh pr view` every 30 seconds (`$STORY_LOOP_MERGE_INTERVAL`).

| Requirement | Otherwise |
| --- | --- |
| PR is open and not a draft | stop |
| No conflicts, not behind a base that requires up to date | stop |
| Latest run of every check, required or not, is success, neutral, or skipped | failed: return to the CI agent. Running: wait |
| At least one check exists | wait 120 seconds (`$STORY_LOOP_CHECKS_GRACE`), then return to the CI agent unless `--allow-no-checks` |
| GitHub head is the commit verified in this run | wait |
| `mergeable`, and not blocked by branch protection | wait |

All of it must hold on two polls in a row. The merge uses `--match-head-commit`, and never `--admin`. With a merge queue, the driver waits until the PR is actually merged. The result is saved to `merge.json`.

After QE PASS, the PR title and body mention that QE passed. After the round limit, they must not claim a pass. The body includes a Remaining QE defects section copied from the last QE report.

## Run directory

```text
<repo>/.story-loop/runs/<id>/
  state.json            phase, round, sweAgentId, baseSha, workdir, pending defects, prUrl, qePassed, hangRetries
  prompt.txt            prompt for the current Task spin
  original-prompt.txt   original spin prompt, kept during hang recovery
  watch-state.json      last hang-check snapshot
  hang-N.json           watch report that triggered recovery N
  hang-report.json      latest hang report written by the parent chat
  last-reply.txt        written by the parent chat after each Task agent
  qe-round-N.json       validated report
  qe-round-N.raw.txt    full QE reply
  pending-defects.json  last blocking+minor defect list (also used at the round limit and after CI FAIL)
  pr.json               PR agent report
  merge.json            merge and cleanup result
  pr.raw.txt            full PR agent reply
  ci-round-N.json       validated CI report
  ci-round-N.raw.txt    full CI agent reply
<repo>.worktrees/<id>/  git worktree on branch story/<id> (worktree mode)
```

`state.phase` is one of `implementing`, `verifying`, `fixing`, `finalizing`, `raising-pr`, `checking-ci`, `fixing-ci`, `merging`, `done`. `--resume` re-enters at the phase on disk. The software-engineer Task agent is resumed with the id in `sweAgentId`. Each QE round, the PR agent, and each CI round are new Task agents in this chat.

The driver stdout is one JSON object:

```json
{
  "action": "spin | done | stop",
  "label": "SWE:implement",
  "role": "SWE | QE | PR | CI",
  "model": "grok-4.7-high",
  "promptFile": ".../prompt.txt",
  "workdir": "...",
  "resume": null,
  "subagentType": "generalPurpose",
  "environment": "local",
  "runInBackground": true,
  "watch": true,
  "watchInterval": 60,
  "stallTimeout": 180,
  "commandTimeout": 600,
  "maxHangRetries": 2,
  "watchScript": ".../scripts/watch-agent.sh",
  "stopScript": ".../scripts/stop-hung.sh"
}
```

The parent chat starts that agent with the Task tool, then re-runs the driver with `--agent-reply` and `--agent-id`. While `watch` is true, the parent starts the Task in the background and runs `watch-agent.sh` every `watchInterval` seconds. `decision` is `wait`, `inspect`, or `stop`. On `stop`, the parent interrupts the Task, runs `stop-hung.sh`, and re-runs the driver with `--agent-hung` and `--agent-id`. The driver writes a hang-recovery prompt and re-spins the same agent. CI polling of GitHub checks is not a hang until `--merge-timeout`.

## Design choices

- **Cold QE, warm SWE, cold PR, cold CI.** QE has no memory, so it checks what is on disk. SWE is resumed so fixes build on the original chat. The PR agent is a new chat so it cannot rewrite the verified (or exhausted) code under the guise of publishing. The CI agent is a new chat so it reports the GitHub checks as they are, then SWE fixes any failure.
- **SWE owns passing unit tests.** After implement, continue, and fix, SWE runs the project's unit tests and does not finish until they pass. QE still re-runs the tests independently.
- **PR after PASS or after the round limit.** Finalize and Done status run only on PASS. At `--max-rounds` with remaining defects, skip finalize, commit the work, and open a PR that lists every remaining defect. `--no-pr` skips publishing. `--model` does not change the PR agent; that stays `gemini-3-flash` unless `--pr-model` or `$STORY_LOOP_PR_MODEL` is set.
- **CI after the PR.** A dedicated agent waits until every check finishes. Failures go back to SWE, the same way QE defects do. Merge waits for QE PASS and CI PASS. `--model` does not change the CI agent; that stays `cursor-grok-4.6-high` unless `--ci-model` is set.
- **Report in the reply, not a file.** QE needs no write permission, which keeps its read-only rule enforceable. The driver writes the files.
- **Tamper check on tracked files only.** Test runs often create untracked output, so untracked changes only warn.
- **Worktree beside the repo.** Test runners in the main checkout never scan it, and the editor checkout stays clean. Task agents are told to use that workdir for every command.
- **Gates stop the loop.** If the story says to stop at an open decision and the code guesses it, QE returns `BLOCKED_ON_GATE` and the driver exits 3 instead of publishing.
- **Agents are Task subagents in this chat.** `run-story-loop.sh` is bash. It never starts `cursor-agent` and has no TypeScript. The parent session reads `action: spin` and starts `generalPurpose` local Task agents.
- **Hung agents are watched, stopped, and retried.** The parent checks a running Task on `watchInterval`. A silent or looping command is interrupted, leftover workdir processes are stopped, and the same agent is resumed to fix the cause and retry. `--no-watch` restores foreground Task waits.
- **Credentials stay out of prompts.** `check-keys.sh` reports only `ok` and the source for `GH_TOKEN`, the only variable used as a GitHub token. Cursor auth is the current chat. GitHub tokens are loaded by `raise-github-pull-request` scripts at command time.

## Adapting to another repository

1. Copy the example config, then edit `context`, `qeChecks`, `forbiddenContent`, and `finalizeInstructions` to that repo's rules.
2. If stories are not markdown tables with a `Status` row, leave `preflight` out. Only the acceptance section is required.
3. Put hard rules in `forbiddenContent` when a regex can catch them. Put judgment rules in `qeChecks`.
4. Run `--dry-run` on one Ready story and read the prompts before the first real run.

## Limits

- Local runtime only, one story at a time. Parallel stories need separate worktrees, which `<id>` naming already gives, but each run needs its own invocation.
- Verification needing another operating system, real hardware, or live credentials is reported `unverifiable`, never passed.
- Task model ids must be ones this Cursor session accepts. Defaults are `grok-4.7-high` (SWE), `cursor-grok-4.6-high` (QE), `gemini-3-flash` (PR), and `cursor-grok-4.6-high` (CI).
