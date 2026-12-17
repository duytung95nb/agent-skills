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
| `sweConstraints` | `[]` | Extra rules for the engineer |
| `finalizeInstructions` | set status Done | What SWE does after PASS. `{{storyFile}}`, `{{storyId}}` are replaced |
| `finalizeChecks` | `[]` | Shell commands that must exit 0 after finalize |
| `forbiddenContent` | `[]` | `{id, pattern, message, pathPattern?, excludePathPattern?}` regex rules over changed files, line by line |
| `secretScan` | `true` | Built-in key patterns plus `.env*` (not `.env.example`) and `*.pem` |
| `scrubEnv` | `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` | Variables removed before agents start |
| `maxRounds` | `3` | QE rounds |

## QE report

QE ends its reply with one fenced `json` block. The runner validates it with zod and, if it is missing or invalid, asks the same QE agent once to restate it.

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

The runner does not take `PASS` on faith. It counts as a pass only if there is no failed criterion, no `checksRun` entry with a non-zero exit code, no blocker or major defect, and no static-check defect. `unverifiable` criteria do not block a pass; they are printed and must be reported to the user.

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

`created` and `existing` require `url`. `failed` fails the run (exit 2) even though QE already passed; `--resume` retries only the PR phase.

## Run directory

```text
<repo>/.story-loop/runs/<id>/
  state.json            phase, round, sweAgentId, baseSha, workdir, pending defects, prUrl
  qe-round-N.json       validated report
  qe-round-N.raw.txt    full QE reply
  pr.json               PR agent report after QE PASS
  pr.raw.txt            full PR agent reply
<repo>.worktrees/<id>/  git worktree on branch story/<id> (worktree mode)
```

`state.phase` is one of `implementing`, `verifying`, `fixing`, `finalizing`, `raising-pr`, `done`. `--resume` re-enters at the phase on disk, resuming the SWE session with `Agent.resume(sweAgentId)`. The PR agent is always a new session.

## Design choices

- **Cold QE, warm SWE, cold PR.** QE has no memory, so it checks what is on disk. SWE keeps its context, so fixes build on the original reasoning. The PR agent is a new session after PASS so it cannot rewrite the verified code under the guise of publishing.
- **PR only after an effective PASS.** Finalize and commit run first. `--no-pr` skips publishing. `--model` does not change the PR agent; that stays `gemini-3-flash` unless `--pr-model` or `$STORY_LOOP_PR_MODEL` is set.
- **Report in the reply, not a file.** QE needs no write permission, which keeps its read-only rule enforceable. The runner writes the files.
- **Tamper check on tracked files only.** Test runs often create untracked output, so untracked changes only warn.
- **Worktree beside the repo.** Test runners in the main checkout never scan it, and the editor checkout stays clean.
- **Gates stop the loop.** If the story says to stop at an open decision and the code guesses it, QE returns `BLOCKED_ON_GATE` and the runner exits 3 instead of fixing.
- **Provider keys scrubbed.** Agents inherit the environment, so removing paid-provider keys makes tests that call real services fail instead of spending money.

## Adapting to another repository

1. Copy the example config, then edit `context`, `qeChecks`, `forbiddenContent`, and `finalizeInstructions` to that repo's rules.
2. If stories are not markdown tables with a `Status` row, leave `preflight` out. Only the acceptance section is required.
3. Put hard rules in `forbiddenContent` when a regex can catch them. Put judgment rules in `qeChecks`.
4. Run `--dry-run` on one Ready story and read both prompts before the first real run.

## Limits

- Local runtime only, one story at a time. Parallel stories need separate worktrees, which `<id>` naming already gives, but each run needs its own invocation.
- Verification needing another operating system, real hardware, or live credentials is reported `unverifiable`, never passed.
- The runner is built on the `@cursor/sdk` beta (`^1.6.0`). Message types it does not handle are ignored.
