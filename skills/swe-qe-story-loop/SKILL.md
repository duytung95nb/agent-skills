---
name: swe-qe-story-loop
description: Implement a user story with a software-engineer agent, verify it with a fresh quality-engineer agent, send defects back until QE passes, then open a GitHub pull request with a dedicated agent, check CI with a dedicated agent, and fix CI failures. After QE PASS and CI PASS, wait for a human to confirm the merge, or start closeout immediately when the user asked to close out automatically, then start a closeout agent that follows story-closeout. If QE still fails at the round limit, open the PR anyway, list remaining defects, still check CI, and do not merge. After a finished feature run, a lesson agent may propose reusable crew lessons and open a separate pull request into the default branch. Use when the user says "implement US-07 with QE", "run the SWE/QE loop", "have a QE agent verify the story", "verify this story's implementation", wants an engineer agent's work checked, fixed, and raised as a PR automatically, or asks to close out automatically after QE and CI pass.
---

# SWE / QE Story Loop

You (this chat) are the orchestrator. Bash scripts do keys, preflight, isolation, prompts, static checks, and report parsing. You start each engineer **in this same chat** with the Task tool. Do not run `cursor-agent`, Node, or TypeScript. Do not ask the user to open another chat. Do not implement the story yourself.

- **SWE** implements the story, writes unit tests, and does not finish until those tests pass. Resume that same Task agent for fixes. SWE never marks the story Done.
- **QE** is a new Task agent every round. It sees only the repo, the story, and the diff. It is read-only, reproduces every claim, and returns a JSON report.
- Defects go back to the same SWE agent. The loop ends on PASS, a gate, or the round limit.
- **PR** is a new Task agent after QE PASS, and also after the round limit if QE still failed. It follows `raise-github-pull-request`. Default model: `gemini-3-flash`. At the round limit, the PR body lists every remaining defect. Do not mark the story Done in that case.
- **CI** is a new Task agent after the pull request. It is read-only, waits until every check finishes, and returns a JSON report. CI failures go back to the same SWE agent. After a QE PASS, QE runs again on the CI fix before closeout.
- **CLOSEOUT** is a new Task agent after QE PASS and CI PASS, once a human confirmed the merge or the user asked to close out automatically. It follows `story-closeout`: merge the implementation PR, clean up the story worktree and its local and remote branches, update story status on a separate PR, merge that PR, and clean up the status worktree and its branches. Default model: `cursor-grok-4.6-high`.
- **LEARN** is a new Task agent after the feature loop. It proposes reusable lessons from the run, then a second LEARN agent opens a lesson pull request into the default branch. Do not merge that pull request.

The story file is the oracle. QE checks its "Done when" list, standing constraints in the configured context files, and the definition of done. Deterministic checks (secrets, forbidden patterns, empty diff) run before each QE round at no token cost.

The crew roster is the source of truth for each role. The driver reads [crew/roster.yaml](crew/roster.yaml) for model, session (`resume` or `fresh`), and writes (`true`, `false`, `git-only`, or `crew-only`). An asset repo may override only `model` with committed `.story-loop.roster.yaml`; session, writes, report, and card stay on the skill roster. Each spin injects [crew/shared.md](crew/shared.md) and that role's card ([crew/swe.md](crew/swe.md), [crew/qe.md](crew/qe.md), [crew/pr.md](crew/pr.md), [crew/ci.md](crew/ci.md), [crew/closeout.md](crew/closeout.md), [crew/learn.md](crew/learn.md)). An asset repo may extend those cards from committed `.story-loop.crew/` files. Put a skill-wide lesson on the skill card; put a repo lesson on the asset extension.

## How It Works

1. **Keys** (no tokens). `check-keys.sh` confirms `GH_TOKEN` unless `--no-pr`. `--learn` with `--no-pr` still needs `GH_TOKEN`. It prints presence and source only. Cursor auth is this chat; no `CURSOR_API_KEY` is required. Do not put tokens in Task prompts.
2. **Preflight** (no tokens). Resolve the story, check status, open gates, "needs no code", and that dependencies are Done. Refuse otherwise.
3. **Isolate.** Create a git worktree on `story/<id>` beside the repo (`<repo>.worktrees/<id>`). `--in-place` uses the current checkout.
4. **Implement.** The driver prints `"action":"spin"` for SWE. You start that agent with Task in this chat and watch it until it returns. SWE implements the story, writes unit tests, and does not finish until those tests pass. Later fixes **resume** that agent id. If the agent hangs or loops, stop it, resume it with the hang report, and retry.
5. **Static checks.** Secrets, `.env`/key files, configured forbidden patterns, empty diff.
6. **QE round.** You start a **new** Task agent. It fills a criterion table and returns one fenced JSON report. The driver fingerprints tracked files and fails the round if QE edited any.
7. **Fix.** On FAIL, blocker and major defects go back to the same SWE agent.
8. **Commit verified work.** On PASS, commit the implementation on the story branch. Do not mark the story Done.
9. **Pull request.** You start a new Task agent (`gemini-3-flash` unless `--pr-model`). It follows `raise-github-pull-request`. Its scripts load the GitHub token per command and do not print it. Skip with `--no-pr`.
10. **CI check.** You start a new Task agent (`cursor-grok-4.6-high` unless `--ci-model`). It waits until every pull request check finishes, or until `--merge-timeout`. PASS requires at least one check and every check pass or skipped. The driver fingerprints tracked files and fails the round if CI edited any.
11. **CI fix.** On FAIL, the driver turns each failed check into a blocker defect and resumes the same SWE agent. SWE does not commit or push. The driver commits, the PR agent pushes, and CI is checked again. After a QE PASS, QE verifies the new commit before closeout. CI fix rounds are capped by `--max-rounds`.
12. **Human confirm, then closeout.** After QE PASS and CI PASS, the driver stops and asks the human to confirm merge. Do not invent a yes. After they confirm, re-run with `--resume --confirm-merge`. If the user asked to close out automatically, pass `--auto-closeout` and start CLOSEOUT as soon as QE and CI pass. Then start a CLOSEOUT Task agent (`cursor-grok-4.6-high` unless `--closeout-model`). It follows `story-closeout`. Skip closeout with `--no-merge`. `--no-pr` also skips publishing, CI, and closeout.
13. **Round limit.** If QE still fails at `--max-rounds`, do not mark Done, commit the work, and start the PR agent with remaining defects in the prompt. That agent must list every defect in the PR body. CI is still checked and fixed. This PR is never merged.
14. **Lessons.** After a successful closeout, or after a round-limit publish, the driver creates a worktree on `crew/lessons-<id>` from the default branch and starts LEARN. LEARN returns a lesson JSON report. `NONE` skips the lesson pull request. `PROPOSE` appends accepted bullets to `.story-loop.crew/<role>.md` and opens a pull request into the default branch. Skip with `--no-learn`. `--no-pr` also skips learn unless `--learn` is set and `GH_TOKEN` is present. The lesson pull request is never merged.

State lives in `<repo>/.story-loop/runs/<id>/`. Each Task spin writes its prompt, reply, report, hang files, and watch state under `agents/<role>/<nn>-<slug>/` in that run directory. Those files are added to `.git/info/exclude` and never committed. A later spin never overwrites an earlier spin's files.

## Usage

Run from inside the repository that holds the story. `<skill-dir>` is where the skill is installed, for example `~/.cursor/skills/swe-qe-story-loop`.

```bash
bash <skill-dir>/scripts/check-keys.sh
bash <skill-dir>/scripts/run-story-loop.sh <story-file-or-id> [options]
```

Python 3 is required (JSON only). There is no Node or npm step. Opening a PR needs `GH_TOKEN` in the environment or in `.env` / `.env.local`. Check keys before a run. Every run spends Cursor usage: confirm that spend with the user before a real run, and start with `--dry-run`. When the key check says `GH_TOKEN` is present, do not ask the user to set it up.

**Arguments:**
- `<story-file-or-id>` - path to the story markdown, or an id like `US-07` when `storiesDir` is set in the config

**Options:**
- `--dry-run` - preflight and print SWE, QE, PR, CI, CLOSEOUT, and LEARN prompts, including any asset roster overlay and crew extensions; starts no agents
- `--max-rounds <n>` - QE rounds before publishing with remaining defects, and CI fix rounds after a PR (default 3)
- `--model <id>`, `--swe-model <id>`, `--qe-model <id>`, `--pr-model <id>`, `--ci-model <id>`, `--closeout-model <id>`, `--learn-model <id>` - defaults come from [crew/roster.yaml](crew/roster.yaml). `--model` or `$STORY_LOOP_MODEL` sets SWE and QE only. These flags and variables override `model` in the agents YAML, which overrides `.story-loop.roster.yaml`, which overrides the skill roster. The id must be one the Task tool accepts
- `--learn` - run LEARN even when the default would skip it. With `--no-pr`, this also requires `GH_TOKEN`
- `--no-learn` - skip LEARN and the lesson pull request
- `--qe-only` - skip implementation; verify existing work
- `--resume` - continue an interrupted, gated, or exhausted run
- `--in-place`, `--allow-dirty`, `--base <sha>`, `--no-commit`
- `--no-pr` - skip publishing, CI, and closeout
- `--no-merge` - stop after CI is green; do not wait for closeout
- `--confirm-merge` - with `--resume`, record that a human confirmed the implementation pull request merge
- `--auto-closeout` - after QE PASS and CI PASS, start closeout immediately. Use this when the user asked to close out automatically. Do not combine with `--no-merge` or `--no-pr`
- `--merge-method squash|merge|rebase` - default `squash`
- `--merge-timeout <seconds>` - longest wait for CI and mergeability (default 1800)
- `--watch-interval <seconds>` - how often to inspect a running Task agent (default 60)
- `--stall-timeout <seconds>` - no-progress wait before a hang is stopped (default 180)
- `--command-timeout <seconds>` - longest a workdir command may run without progress (default 600)
- `--max-hang-retries <n>` - hang recoveries per spin before the loop stops (default 2)
- `--no-watch` - start Task agents in the foreground and skip hang checks
- `--allow-no-checks` - merge when the pull request reports no CI checks. Only when the user says the repository has no CI
- `--config <path>` - default `<repo>/.story-loop.json`
- `--agents <path>` - per-agent YAML, default `<repo>/.story-loop.agents.yaml`
- `--agent-reply <file>` / `--agent-id <id>` - you pass these after each Task agent returns
- `--agent-hung <file>` / `--agent-id <id>` - you pass these after stopping a hung Task agent

## Check keys before you start

```bash
bash <skill-dir>/scripts/check-keys.sh
```

Add `--no-pr` when the loop will use `--no-pr` and will not use `--learn`. The command prints JSON and nothing else. A present key looks like `"githubToken": {"ok": true, "name": "GH_TOKEN", "source": "environment"}`. Exit 0 means every required key is set. Exit 1 means `GH_TOKEN` is missing.

- When `"ok": true`, start the loop. Do not ask the user to set, confirm, or paste a key.
- When missing, stop. Name `GH_TOKEN`. The user exports it or adds it to `.env` outside this chat. Do not ask them to paste the value here.
- Do not run `env`, `printenv`, `echo`, `set`, `cat .env`, `gh auth token`, or `bash -x` to inspect a key. Do not put a key in a command, a prompt, a log, or a file you write.

## Spin agents in this chat

`run-story-loop.sh` never starts an agent. After each invocation, read **stdout JSON** (`action` is `spin`, `done`, or `stop`).

When `action` is `spin`, start a Task subagent **in this session**:

- `subagent_type`: `generalPurpose`
- `environment`: `local` (never cloud)
- `run_in_background`: `true` when JSON `watch` is true; otherwise `false`
- `model`: the JSON `model`
- `resume`: the JSON `resume` string when it is not null. The roster `session` field decides this: `resume` keeps the same Task agent, `fresh` starts a new one. Reformat and hang recovery still resume the agent that just ran. Omit `resume` when it is null
- `prompt`: the **full** contents of `promptFile` (Read the file; do not paraphrase)
- `description`: the JSON `label`

The prompt names the mandatory `workdir`. The subagent must run every file, git, and test command there. Do not implement the story yourself while the loop runs.

When `watch` is true, stay in this turn and inspect the running agent every `watchInterval` seconds. Do not end the turn while that Task is still running.

1. Record the Task agent id, the start time, and the background output path.
2. Wait `watchInterval` seconds, then run:
   ```bash
   bash <watchScript> --workdir <workdir> --run-dir <spinDir> --role <role> --agent-id <id> --started-at <epoch> --stall-timeout <stallTimeout> --command-timeout <commandTimeout> --ci-timeout <ciTimeout> [--terminals-dir <cursor-terminals-dir>]
   ```
   Pass `--reset` on the first check of a spin. Read the JSON `decision`. Use JSON `spinDir` so this spin's `watch-state.json` stays in that spin folder.
3. `wait`: the agent is progressing, or CI is still polling checks. Check again.
4. `inspect`: read the watch JSON, the subagent transcript tail, running terminals, and workdir processes. If the current command is a long but healthy job (tests still printing, CI still polling, files still changing), keep waiting. If it is hung, looping, waiting on stdin, or retrying the same command with no fix, treat it as `stop`.
5. `stop`: interrupt that Task (`resume` the agent id, `interrupt`: true, prompt: stop the hung command and wait). Run `bash <stopScript> --workdir <workdir> --run-dir <spinDir> [--terminals-dir ...]`. Write the watch JSON to JSON `hangReportFile`. Re-run the driver with the same story argument and flags, plus `--agent-hung <hangReportFile> --agent-id <id>`. Then start the recovery spin from the new stdout JSON. The same agent is resumed with a hang-recovery prompt: fix the cause, then retry the original task.
6. When the Task finishes, write the full reply text to JSON `replyFile` and re-run the driver with `--agent-reply <replyFile> --agent-id <id>`.
7. Repeat until `action` is `done` or `stop`.

Write each reply to JSON `replyFile` and each hang report to JSON `hangReportFile`. Those paths belong to the current spin folder.

CI waiting on GitHub checks is expected until `--merge-timeout`. CLOSEOUT waiting on `merge.py` is expected for the same timeout. Do not stop a CI or CLOSEOUT agent only because `gh` is still running. Stop it when the agent itself is idle, looping, or past that timeout with no progress.

If hang recoveries for one spin exceed `maxHangRetries`, the driver stops. Report the hang report and `--resume` options.

When `watch` is false, wait for the Task to return, then follow step 6.

Do not run `cursor-agent`, `spin-agent.sh`, or any Node/tsx runner.

## The CI, confirm, and closeout steps

The CI Task agent waits for pull request checks, so that Task can run for up to `--merge-timeout`. The CLOSEOUT Task agent may wait on merge.py for the same timeout. Run a long driver call in the background and wait for it to finish; do not start a second one. Pass the same merge options on every driver call.

CI FAIL goes back to SWE. The loop exits 5 without merging when CI is still failing after `--max-rounds` CI fixes. After QE PASS and CI PASS, the driver also exits 5 with `awaitingHumanConfirm` true unless `--auto-closeout` was given. Ask the human to confirm merge of the pull request URL. Do not invent a yes. After they confirm, re-run with `--resume --confirm-merge` and start the CLOSEOUT agent the driver asks for. When the user asked to close out automatically, start the CLOSEOUT agent as soon as the driver asks, without waiting for another yes.

Do not merge by hand, force, or bypass protection. After a closeout failure is fixed, `--resume` retries closeout on an automatic run, and `--resume --confirm-merge` retries after a human confirmation. If new commits landed on the story branch after QE passed, `--resume` runs another QE round before asking again.

Closeout cleanup never discards local work: a worktree with changes, or a branch with unmerged commits, is kept and reported. After each merge, cleanup removes the worktree and deletes the matching local and remote branches when the tip is the merged commit. After the status pull request merges, closeout fetches the default branch and fast-forwards the main checkout only when it is clean and already on that branch.

**Examples:**

```bash
bash scripts/run-story-loop.sh US-07 --dry-run
bash scripts/run-story-loop.sh US-07
bash scripts/run-story-loop.sh US-07 --auto-closeout
bash scripts/run-story-loop.sh US-07 --qe-only --in-place --no-pr
bash scripts/run-story-loop.sh US-07 --resume --max-rounds 5
bash scripts/run-story-loop.sh US-07 --resume --confirm-merge
```

## Setup per repository

The runner works with no config, using only the story's "Done when" section. For standing constraints, copy a config to `<repo>/.story-loop.json`. For the social-channel-building-tool repository use `examples/social-channel-building-tool.story-loop.json`. To override models for one repository, copy [examples/story-loop.roster.yaml](examples/story-loop.roster.yaml) to `<repo>/.story-loop.roster.yaml`. To extend crew cards, copy [examples/story-loop.crew/shared.md](examples/story-loop.crew/shared.md), [swe.md](examples/story-loop.crew/swe.md), [qe.md](examples/story-loop.crew/qe.md), [pr.md](examples/story-loop.crew/pr.md), [ci.md](examples/story-loop.crew/ci.md), [closeout.md](examples/story-loop.crew/closeout.md), and [learn.md](examples/story-loop.crew/learn.md) to `<repo>/.story-loop.crew/` and commit them. Config fields, crew overlays, the QE report schema, and the learn report schema are in [reference.md](reference.md).

Install `raise-github-pull-request` and `story-closeout` next to this skill so the PR agent and the CLOSEOUT agent can use their scripts. Without `raise-github-pull-request`, the PR agent still runs and uses `gh` with `GH_TOKEN` loaded from `.env`. Without `story-closeout`, closeout stops until that skill is installed.

## Crew roster and cards

Every run loads [crew/roster.yaml](crew/roster.yaml). That file sets each role's model, whether the Task agent is resumed or started fresh, whether it may write, which JSON report it returns, and which card is injected into the prompt. Copy [examples/story-loop.roster.yaml](examples/story-loop.roster.yaml) to `<repo>/.story-loop.roster.yaml` to override `model` for that repository. The overlay cannot change `session`, `writes`, `report`, or `card`.

```yaml
crew:
  qe:
    model: cursor-grok-4.6-high
    session: fresh
    writes: false
    report: qe
    card: crew/qe.md
```

Edit the roster when the driver should start a role differently in every repo. Edit `<repo>/.story-loop.roster.yaml` when only that asset repo should use different models. Edit the skill role card when every repo should follow a new lesson. Edit `<repo>/.story-loop.crew/<role>.md` when only that asset repo should follow it. A present extension file extends the skill card; it does not replace it. Missing files are allowed. `--dry-run` prints the resolved models, session, writes, skill cards, and any asset extensions.

## Configure each agent

Optional `<repo>/.story-loop.agents.yaml` can add persona, instructions, extra context, or skills for one role. For a model-only change, use `.story-loop.roster.yaml`. The overlay cannot change `session` or `writes`; those stay on the roster. Fields are in [reference.md](reference.md).

## Output

Progress streams to stderr. Stdout is one JSON object. Exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Next spin, closeout finished, or round-limit PR opened (`qePassed` is false) |
| 1 | Startup or config error |
| 2 | Run failed mid-flight, QE or CI edited files, or PR failed |
| 3 | QE blocked on a gate (open decision) |
| 4 | Preflight refused the story |
| 5 | The PR is open, but CI is still failing, a human has not confirmed merge, or closeout did not finish. `--auto-closeout` skips the human wait |

```text
[Keys] GH_TOKEN ok (environment)
[Preflight] US-07 ok (docs/.../US-07-....md)
[runner] US-07 workdir=/.../repo.worktrees/US-07 base=a1b2c3d phase=implementing
[SWE:implement] model=grok-4.7-high
[Static] 0 violation(s)
[QE:round-1] verdict=FAIL criteria=7 blocking=1
  DEF-1 [major] src/preload/index.ts:14 exposes an extra operation
[QE:round-3] verdict=FAIL criteria=7 blocking=1
[runner] US-07 still failing after 3 QE round(s); opening a PR that lists remaining defects
[PR:raise] model=gemini-3-flash
[PR] status=created url=https://github.com/org/repo/pull/12
[CI:round-1] model=cursor-grok-4.6-high
[CI:round-1] verdict=PASS
[DONE] US-07 did not pass QE after 3 round(s); published with remaining defects
  pull request: https://github.com/org/repo/pull/12
```

## Present Results to User

When the driver ends, report:

1. The exit code and `qePassed`. If `qePassed` is false, say QE did not pass and list remaining defects from the JSON or the latest QE `report.json` under `.story-loop/runs/<id>/agents/qe/`. Never describe those as passed.
2. Round count and, per round, the QE verdict and blocking defects.
3. Any `unverifiable` criteria with the reason.
4. Whether CI passed, and any remaining CI failures from the latest CI `report.json` under `.story-loop/runs/<id>/agents/ci/`. Whether a human still needs to confirm merge (`awaitingHumanConfirm`). Whether closeout finished (`merged`, and the CLOSEOUT `report.json` under `.story-loop/runs/<id>/agents/closeout/`). The pull request URL (from `[PR]` or the PR `report.json` under `.story-loop/runs/<id>/agents/pr/`). If `--no-pr`, say where the work is: branch `story/<id>` and the worktree path, with `git diff <base>..story/<id>` to review. If the user asked to close out automatically, do not wait for a merge confirmation after QE and CI pass.
5. The LEARN verdict, and the lesson pull request URL if one was opened. Say that a person reviews that pull request. Never merge it.
6. For exit 3, the gate id and what the user must decide. For exit 2, whether QE or CI tampered, the PR failed, LEARN edited files outside `.story-loop.crew/`, or a Task agent stayed hung after the hang retries, and the options: raise `--max-rounds` and `--resume`, fix by hand then `--qe-only`, `--resume` to retry the PR, CI check, or lesson step, or stop. If a hang stopped the run, name the last command and the hang report under that spin folder in `.story-loop/runs/<id>/agents/`.

Link each subagent as `[SWE](id)`, `[QE](id)`, `[PR](id)`, `[CI](id)`, `[CLOSEOUT](id)`, `[LEARN](id)` using the Task agent ids. Do not merge or delete the worktree yourself; the CLOSEOUT agent does that after a human confirms, or immediately after QE PASS and CI PASS when the user asked to close out automatically. The PR agent pushes the story branch; do not push a second time yourself. Do not merge the lesson pull request. When the driver stops with `awaitingHumanConfirm`, ask the human. Do not pass `--confirm-merge` until they confirm. When the user asked to close out automatically, pass `--auto-closeout` from the start of the run.

## Rules for the agent running this skill

- Do not edit files in the worktree while the loop runs. The driver and the SWE own it. You may inspect processes, transcripts, and command output, and you may stop a hung workdir process.
- While a watched Task is running, check it every `watchInterval` seconds. If it is hung or looping, stop it, recover through the driver, and retry. Do not wait forever on a silent command.
- Do not mark the story Done yourself. Status updates happen in closeout after the implementation pull request is merged. A round-limit PR must not set status Done.
- Do not invent a human merge confirmation. Ask, then pass `--resume --confirm-merge` only after the human confirms. If the user asked to close out automatically, pass `--auto-closeout` and do not wait for another yes after QE and CI pass.
- Do not run closeout yourself. Start the CLOSEOUT Task agent when the driver asks.
- Do not paraphrase a QE failure away. Show the defects as reported.
- If preflight refuses the story, report the reasons. Do not use `--in-place` or edit the story to get around a gate.
- Do not open the pull request yourself. Start the PR Task agent when the driver asks. Use `--no-pr` only when the user asked not to publish.
- Do not check or fix CI yourself. Start the CI Task agent when the driver asks. CI failures go back to SWE through the driver. Start the CLOSEOUT Task agent when the driver asks after a human confirms merge, or immediately after QE PASS and CI PASS when `--auto-closeout` is set.
- Do not extract lessons or open the lesson pull request yourself. Start the LEARN Task agent when the driver asks. Do not merge the lesson pull request. Do not write lessons onto `story/<id>`.
- Run `check-keys.sh` before the loop. If it reports `GH_TOKEN` present, do not ask the user about it. If it reports missing, name the variable and stop. Never print, repeat, or request a key value.

## Troubleshooting

- **`GH_TOKEN is not set` / PR agent failed on auth**: the user exports `GH_TOKEN` (classic token, `repo` scope) or adds it to `.env`. Do not run `gh auth login` and do not ask them to paste the token. Run `check-keys.sh` again, then `--resume` to retry the PR.
- **`working tree has uncommitted changes`**: worktree mode starts from HEAD. Commit or stash, or use `--in-place` (with `--allow-dirty` or `--qe-only`).
- **`state already exists`**: use `--resume`, or delete `.story-loop/runs/<id>/` to start over.
- **`QE round N changed tracked files`**: QE broke its read-only rule. Inspect `git diff`, undo, and `--resume`.
- **`QE gave no valid report`**: the raw reply is saved as `reply.txt` in that QE spin folder under `.story-loop/runs/<id>/agents/qe/`.
- **`PR agent gave no valid report`**: the raw reply is saved as `reply.txt` in that PR spin folder under `.story-loop/runs/<id>/agents/pr/`.
- **`CI agent gave no valid report`**: the raw reply is saved as `reply.txt` in that CI spin folder under `.story-loop/runs/<id>/agents/ci/`.
- **`LEARN agent gave no valid report`**: the raw reply is saved as `reply.txt` in that LEARN spin folder under `.story-loop/runs/<id>/agents/learn/`.
- **`CLOSEOUT agent gave no valid report`**: the raw reply is saved as `reply.txt` in that CLOSEOUT spin folder under `.story-loop/runs/<id>/agents/closeout/`.
- **`awaitingHumanConfirm`**: ask the human to confirm merge. After they confirm, `--resume --confirm-merge`. If the user asked to close out automatically, `--resume --auto-closeout`.
- **`story-closeout skill is not installed`**: install `story-closeout` next to this skill, then `--resume --confirm-merge`, or `--resume` on an automatic-closeout run.
- **`learn worktree changed paths outside .story-loop.crew/`**: LEARN or the lesson publish step edited product files. Inspect the lesson worktree, undo, and `--resume`.
- **`another lesson pull request is already open`**: review or close that pull request, then `--resume`. Do not force-push.
- **`CI round N changed tracked files`**: the CI agent broke its read-only rule. Inspect `git diff`, undo, and `--resume`.
- **`CI still failing after N fix round(s)`**: raise `--max-rounds` and `--resume`, or fix the branch by hand and `--resume`.
- **Tests inside the worktree fail on missing modules**: the worktree has no `node_modules`. The SWE installs dependencies as part of its work; if QE reports missing tooling, add the install command to `verifyCommands`.
- **Unit tests fail after SWE implements or fixes**: resume the same SWE agent and have it fix the failures. SWE must not finish while a unit test that should pass is failing.
- **A Task agent runs with no progress**: follow the watch loop. Inspect the last command and output, stop the hung process, pass `--agent-hung`, and resume that agent to fix and retry. If the driver stops after `maxHangRetries`, inspect `hang-N.json` in that spin folder and `--resume`.
- **A live npm or node command sits on a warning and never exits**: treat it as hung once `stallTimeout` or `commandTimeout` is reached with no new output. Stop it, fix the request or the wait, then retry.
- **Pull request CI fails after the PR is opened**: the CI agent reports the failing checks. The same SWE agent fixes them. Do not mark the run passed while CI is red.
