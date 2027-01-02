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
| `finalizeInstructions` | set status Done | What CLOSEOUT does after the implementation PR is merged. `{{storyFile}}`, `{{storyId}}` are replaced. Not run at the round limit |
| `finalizeChecks` | `[]` | Shell commands that must exit 0 after status document updates. Not run at the round limit |
| `forbiddenContent` | `[]` | `{id, pattern, message, pathPattern?, excludePathPattern?}` regex rules over changed files, line by line |
| `secretScan` | `true` | Built-in key patterns plus `.env*` (not `.env.example`) and `*.pem` |
| `scrubEnv` | `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` | Documented for tests; Task subagents inherit this chat's environment |
| `maxRounds` | `3` | QE rounds. After the last FAIL, a PR is opened with remaining defects listed |
| `watchInterval` | `60` | Seconds between hang checks while a Task agent is running |
| `stallTimeout` | `180` | Seconds with no transcript, terminal, or worktree progress before a hang stop |
| `commandTimeout` | `600` | Seconds a workdir command may run without progress before it is treated as hung |
| `maxHangRetries` | `2` | Hang recoveries per spin. After that the driver stops |

## Crew roster and cards

Every run loads `crew/roster.yaml` from the skill directory. Unknown roles and fields are rejected. The six roles `swe`, `qe`, `pr`, `ci`, `learn`, and `closeout` are required. An optional `<repo>/.story-loop.roster.yaml` may then overlay `model` for any subset of those roles. `session`, `writes`, `report`, and `card` stay on the skill roster.

| Field (under `crew.swe`, `.qe`, `.pr`, `.ci`, `.learn`, `.closeout`) | Values | Purpose |
| --- | --- | --- |
| `model` | Task model id | Default model for that role |
| `session` | `resume` or `fresh` | Resume the same Task agent, or start a new one |
| `writes` | `true`, `false`, `git-only`, or `crew-only` | May edit the worktree; read-only with a tracked-file fingerprint; git publish only; or `.story-loop.crew/` only |
| `report` | `none`, `qe`, `pr`, `ci`, `learn`, or `closeout` | JSON report the role must return |
| `card` | relative path | Markdown card injected into that role's prompt |

Prompt order for a role:

1. skill `crew/shared.md`
2. skill role card
3. asset `<repo>/.story-loop.crew/shared.md` if present
4. asset `<repo>/.story-loop.crew/<role>.md` if present
5. `.story-loop.agents.yaml` overlay
6. this story's task rules

Task rules take precedence over the cards. Extensions are loaded from the asset repo root, never from the story worktree. A missing `.story-loop.crew/` file is allowed. A present file extends the matching skill card; it does not replace it. Copy `examples/story-loop.crew/` into the asset repo and commit it. Do not put durable lessons only under `.story-loop/runs/`.

A skill-wide lesson belongs on the skill role card. A repo lesson belongs on the asset extension. A change to how the driver starts or polices a role belongs on the skill roster. A repo-only model change belongs in `.story-loop.roster.yaml`.

The roster uses the same YAML subset as `.story-loop.agents.yaml`.

## `.story-loop.crew/`

Committed path in the asset repo:

```text
<asset-repo>/.story-loop.crew/
  shared.md
  swe.md
  qe.md
  pr.md
  ci.md
  closeout.md
  learn.md
```

`--dry-run` prints the skill card and any asset extension.

## `.story-loop.roster.yaml`

Optional partial overlay of the skill crew roster. Copy `examples/story-loop.roster.yaml` to `<repo>/.story-loop.roster.yaml`. Roles are optional. The only allowed field is `model`. Unknown roles and fields are rejected, including `session`, `writes`, `report`, and `card`.

```yaml
crew:
  qe:
    model: grok-4.7-high
  pr:
    model: grok-4.7-low
```

`--dry-run` prints the overlay path when the file is present.

## `.story-loop.agents.yaml`

Per-agent overlay. Optional; `--agents <path>` reads another file. There is no copy-from example; write the file only when a role needs persona, instructions, extra context, or skills. Unknown roles and fields are rejected. This file can also override `model`. It cannot change `session` or `writes`. Prefer `.story-loop.roster.yaml` when the only change is the model.

| Field (under `agents.swe`, `.qe`, `.pr`, `.ci`, `.learn`, `.closeout`) | Type | Purpose |
| --- | --- | --- |
| `model` | string | Task model id |
| `persona` | string | Who the agent is. Use `\|` for several lines |
| `instructions` | list | Extra rules for this agent |
| `context` | list | Extra files or notes this agent reads first |
| `skills` | list | Skill files this agent reads and follows |

Model precedence, highest first: `--swe-model` / `--qe-model` / `--pr-model` / `--ci-model` / `--closeout-model` / `--learn-model`; then `--model` or `$STORY_LOOP_MODEL` (SWE and QE) or `$STORY_LOOP_PR_MODEL` (PR); then this file; then `.story-loop.roster.yaml`; then `crew/roster.yaml`. `--model` does not change the CI, CLOSEOUT, or LEARN agent.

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

## Learn report

LEARN ends its reply with one fenced `json` block. The driver validates it and, if it is missing or invalid, asks the same LEARN agent once to restate it. Prefer the reply JSON so the driver owns the files.

```json
{
  "storyId": "US-07",
  "verdict": "PROPOSE | NONE",
  "lessons": [
    {
      "role": "qe",
      "rule": "Run the project's typecheck and record the exit code.",
      "evidence": "QE round 1 passed without running typecheck; CI later failed typecheck.",
      "target": ".story-loop.crew/qe.md"
    }
  ]
}
```

`NONE` means no lesson pull request. `PROPOSE` requires at least one lesson. At most two lessons per role. `role` is `shared`, `swe`, `qe`, `pr`, `ci`, `learn`, or `closeout`. `target` must be `.story-loop.crew/<role>.md`.

LEARN runs after a successful closeout, and after a round-limit publish. `--no-learn` skips it. `--no-pr` skips it unless `--learn` is set and `GH_TOKEN` is present. `--learn` also runs it after `--no-merge`. The lesson worktree is `<repo>.worktrees/lessons-<id>` on branch `crew/lessons-<id>`, created from the default branch. Lesson commits never go on `story/<id>`. The driver appends accepted bullets, then LEARN opens a pull request into the default branch. That pull request is never merged by this loop. If another `crew/lessons-*` pull request is already open, the driver stops. Do not force-push.

## Closeout report

CLOSEOUT ends its reply with one fenced `json` block. The driver validates it and, if it is missing or invalid, asks the same CLOSEOUT agent once to restate it.

```json
{
  "storyId": "US-07",
  "status": "done | failed",
  "implementationPrUrl": "https://github.com/owner/repo/pull/12",
  "implementationMerged": true,
  "storyWorktreeRemoved": true,
  "statusPrUrl": "https://github.com/owner/repo/pull/13",
  "statusPrMerged": true,
  "statusWorktreeRemoved": true,
  "error": "only for failed"
}
```

## Human confirm and closeout

After QE PASS and CI PASS, and when `--no-merge` was not given, the driver stops with `awaitingHumanConfirm` unless `--auto-closeout` was given. It does not merge. After a human confirms, `--resume --confirm-merge` starts CLOSEOUT. When the user asked to close out automatically, `--auto-closeout` starts CLOSEOUT as soon as QE and CI pass. CLOSEOUT follows the `story-closeout` skill: qualify, merge the implementation PR, clean up the story worktree and its local and remote branches, update story documents on `story-status/<id>`, open and merge that status PR, then clean up the status worktree and its branches. Qualify, merge polling, and cleanup rules live in that skill's `reference.md`. `--no-pr` skips publishing, CI, and closeout. `--auto-closeout` cannot be combined with `--no-merge` or `--no-pr`.

Round-limit PRs are never merged. Lesson PRs are never merged.

After QE PASS, the PR body mentions that QE passed. After the round limit, the body must not claim a pass. The title always summarizes what the code changes do. When QE reported remaining defects, the last item in the body is a Remaining QE defects section copied from the last QE report.

## Run directory

```text
<repo>/.story-loop/runs/<id>/
  state.json            phase, round, sweAgentId, baseSha, workdir, pending defects, prUrl, qePassed, hangRetries, current spin paths
  config.json           resolved run config
  agents/
    swe/01-implement/
      prompt.txt        prompt for this Task spin
      reply.txt         full reply written by the parent chat
      defects.json      defect snapshot given to a fix spin
      original-prompt.txt  original prompt, kept during hang recovery
      prompt-hang-N.txt hang-recovery prompt
      hang-report.json  hang report written by the parent chat
      hang-N.json       copy of the hang report that triggered recovery N
      watch-state.json  hang-check snapshot for this spin
    qe/01-round-1/
      prompt.txt
      reply.txt
      report.json       validated QE report
      static.json       static-check findings for this round
      pending-defects.json
    qe/02-round-1-reformat/
    pr/01-raise/
    ci/01-round-1/
    closeout/01-run/
    learn/01-propose/
    learn/02-raise-pr/
<repo>.worktrees/<id>/  git worktree on branch story/<id> (worktree mode)
<repo>.worktrees/status-<id>/  git worktree on branch story-status/<id>
<repo>.worktrees/lessons-<id>/  git worktree on branch crew/lessons-<id>
```

Each Task spin gets the next numbered folder under `agents/<role>/`. The driver writes new files only. If a name already exists, it adds a numeric suffix instead of replacing the file. Hang recovery stays in the same spin folder and writes new hang and prompt files. A reformat or retry starts a new spin folder. Older runs may still have the previous flat files at the run root; `--resume` still reads those.

The parent chat writes the Task reply to JSON `replyFile` and a hang report to JSON `hangReportFile`. Watch and stop scripts take JSON `spinDir` as `--run-dir`.

`state.phase` is one of `implementing`, `verifying`, `fixing`, `raising-pr`, `checking-ci`, `fixing-ci`, `awaiting-merge-confirm`, `closing-out`, `learning`, `raising-lesson-pr`, `done`. `state.autoCloseout` is true when the user asked to close out automatically. `--resume` re-enters at the phase on disk. After closeout, `--resume` re-enters learn without merging again. The software-engineer Task agent is resumed with the id in `sweAgentId`. Each QE round, the PR agent, each CI round, the CLOSEOUT agent, and each LEARN spin are new Task agents in this chat.

The driver stdout is one JSON object:

```json
{
  "action": "spin | done | stop",
  "label": "SWE:implement",
  "role": "SWE | QE | PR | CI | CLOSEOUT | LEARN",
  "model": "grok-4.7-high",
  "promptFile": ".../agents/swe/01-implement/prompt.txt",
  "replyFile": ".../agents/swe/01-implement/reply.txt",
  "hangReportFile": ".../agents/swe/01-implement/hang-report.json",
  "spinDir": ".../agents/swe/01-implement",
  "workdir": "...",
  "runDir": ".../.story-loop/runs/US-07",
  "resume": null,
  "session": "resume",
  "writes": "true",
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

- **Crew roster owns role policy.** `crew/roster.yaml` sets model, session, writes, report, and card for SWE, QE, PR, CI, CLOSEOUT, and LEARN. An asset `.story-loop.roster.yaml` may override only `model`. Cold QE, warm SWE, cold PR, cold CI, cold CLOSEOUT, and cold LEARN are roster values: QE has no memory, so it checks what is on disk. SWE is resumed so fixes build on the original chat. The PR agent is a new chat so it cannot rewrite the verified (or exhausted) code under the guise of publishing. The CI agent is a new chat so it reports the GitHub checks as they are, then SWE fixes any failure. CLOSEOUT is a new chat so merge and status updates stay separate from implementation. LEARN is a new chat so lesson extraction stays separate from feature development.
- **Asset repos extend cards.** Skill cards stay the default. `.story-loop.crew/` in the asset repo adds rules; it does not replace the skill cards.
- **SWE owns passing unit tests.** After implement, continue, and fix, SWE runs the project's unit tests and does not finish until they pass. QE still re-runs the tests independently.
- **PR after PASS or after the round limit.** Done status is not set on the implementation branch. At `--max-rounds` with remaining defects, commit the work, and open a PR that lists every remaining defect. `--no-pr` skips publishing. `--model` does not change the PR agent; that stays the roster PR model unless `--pr-model` or `$STORY_LOOP_PR_MODEL` is set.
- **CI after the PR.** A dedicated agent waits until every check finishes. Failures go back to SWE, the same way QE defects do. Closeout waits for QE PASS and CI PASS, then a human confirmation unless `--auto-closeout` was given. `--model` does not change the CI agent; that stays the roster CI model unless `--ci-model` is set.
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
4. Copy `examples/story-loop.roster.yaml` when that repo should use different models than the skill roster.
5. Run `--dry-run` on one Ready story and read the prompts before the first real run.

## Limits

- Local runtime only, one story at a time. Parallel stories need separate worktrees, which `<id>` naming already gives, but each run needs its own invocation.
- Verification needing another operating system, real hardware, or live credentials is reported `unverifiable`, never passed.
- Task model ids must be ones this Cursor session accepts. Defaults come from `crew/roster.yaml`: `grok-4.7-high` (SWE), `cursor-grok-4.6-high` (QE), `gemini-3-flash` (PR), `cursor-grok-4.6-high` (CI), `cursor-grok-4.6-high` (CLOSEOUT), and `cursor-grok-4.6-high` (LEARN).
