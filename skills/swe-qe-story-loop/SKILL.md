---
name: swe-qe-story-loop
description: Implement a user story with a software-engineer agent, verify it with a fresh quality-engineer agent, send defects back until QE passes, then open a GitHub pull request with a dedicated agent, wait for CI, merge it, and remove the worktree. If QE still fails at the round limit, open the PR anyway, list remaining defects, and do not merge. Use when the user says "implement US-07 with QE", "run the SWE/QE loop", "have a QE agent verify the story", "verify this story's implementation", or wants an engineer agent's work checked, fixed, and raised as a PR automatically.
---

# SWE / QE Story Loop

You (this chat) are the orchestrator. Bash scripts do keys, preflight, isolation, prompts, static checks, and report parsing. You start each engineer **in this same chat** with the Task tool. Do not run `cursor-agent`, Node, or TypeScript. Do not ask the user to open another chat. Do not implement the story yourself.

- **SWE** implements the story, writes unit tests, and does not finish until those tests pass. Resume that same Task agent for fixes and finalize.
- **QE** is a new Task agent every round. It sees only the repo, the story, and the diff. It is read-only, reproduces every claim, and returns a JSON report.
- Defects go back to the same SWE agent. The loop ends on PASS, a gate, or the round limit.
- **PR** is a new Task agent after QE PASS, and also after the round limit if QE still failed. It follows `raise-github-pull-request`. Default model: `gemini-3-flash`. At the round limit, the PR body lists every remaining defect. Do not mark the story Done in that case.

The story file is the oracle. QE checks its "Done when" list, standing constraints in the configured context files, and the definition of done. Deterministic checks (secrets, forbidden patterns, empty diff) run before each QE round at no token cost.

## How It Works

1. **Keys** (no tokens). `check-keys.sh` confirms `GH_TOKEN` unless `--no-pr`. It prints presence and source only. Cursor auth is this chat; no `CURSOR_API_KEY` is required. Do not put tokens in Task prompts.
2. **Preflight** (no tokens). Resolve the story, check status, open gates, "needs no code", and that dependencies are Done. Refuse otherwise.
3. **Isolate.** Create a git worktree on `story/<id>` beside the repo (`<repo>.worktrees/<id>`). `--in-place` uses the current checkout.
4. **Implement.** The driver prints `"action":"spin"` for SWE. You start that agent with Task in this chat. SWE implements the story, writes unit tests, and does not finish until those tests pass. Later fixes **resume** that agent id.
5. **Static checks.** Secrets, `.env`/key files, configured forbidden patterns, empty diff.
6. **QE round.** You start a **new** Task agent. It fills a criterion table and returns one fenced JSON report. The driver fingerprints tracked files and fails the round if QE edited any.
7. **Fix.** On FAIL, blocker and major defects go back to the same SWE agent.
8. **Finalize.** On PASS, resume SWE with `finalizeInstructions`. `finalizeChecks` must exit 0. In worktree mode the result is committed on the story branch.
9. **Pull request.** You start a new Task agent (`gemini-3-flash` unless `--pr-model`). It follows `raise-github-pull-request`. Its scripts load the GitHub token per command and do not print it. Skip with `--no-pr`.
10. **Merge and clean up** (no tokens, QE PASS only). The driver waits until every CI check passes and GitHub reports the branch mergeable, merges the pull request (squash unless `--merge-method`), then removes the worktree and the local story branch. Skip with `--no-merge`.
11. **Round limit.** If QE still fails at `--max-rounds`, skip finalize (do not mark Done), commit the work, and start the PR agent with remaining defects in the prompt. That agent must list every defect in the PR body. This PR is never merged.

State and QE reports live in `<repo>/.story-loop/runs/<id>/` (added to `.git/info/exclude`, never committed).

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
- `--dry-run` - preflight and print SWE, QE, and PR prompts; starts no agents
- `--max-rounds <n>` - QE rounds before publishing with remaining defects (default 3)
- `--model <id>`, `--swe-model <id>`, `--qe-model <id>`, `--pr-model <id>` - engineer defaults to `grok-4.7-high`, quality engineer to `cursor-grok-4.6-high`, PR agent to `gemini-3-flash`. `--model` or `$STORY_LOOP_MODEL` sets SWE and QE only. These flags and variables override `model` in the agents YAML. The id must be one the Task tool accepts
- `--qe-only` - skip implementation; verify existing work
- `--resume` - continue an interrupted, gated, or exhausted run
- `--in-place`, `--allow-dirty`, `--base <sha>`, `--no-commit`, `--no-pr`
- `--no-merge` - stop after the pull request is opened
- `--merge-method squash|merge|rebase` - default `squash`
- `--merge-timeout <seconds>` - longest wait for CI and mergeability (default 1800)
- `--allow-no-checks` - merge when the pull request reports no CI checks. Only when the user says the repository has no CI
- `--config <path>` - default `<repo>/.story-loop.json`
- `--agents <path>` - per-agent YAML, default `<repo>/.story-loop.agents.yaml`
- `--agent-reply <file>` / `--agent-id <id>` - you pass these after each Task agent returns

## Check keys before you start

```bash
bash <skill-dir>/scripts/check-keys.sh
```

Add `--no-pr` when the loop will use `--no-pr`. The command prints JSON and nothing else. A present key looks like `"githubToken": {"ok": true, "name": "GH_TOKEN", "source": "environment"}`. Exit 0 means every required key is set. Exit 1 means `GH_TOKEN` is missing.

- When `"ok": true`, start the loop. Do not ask the user to set, confirm, or paste a key.
- When missing, stop. Name `GH_TOKEN`. The user exports it or adds it to `.env` outside this chat. Do not ask them to paste the value here.
- Do not run `env`, `printenv`, `echo`, `set`, `cat .env`, `gh auth token`, or `bash -x` to inspect a key. Do not put a key in a command, a prompt, a log, or a file you write.

## Spin agents in this chat

`run-story-loop.sh` never starts an agent. After each invocation, read **stdout JSON** (`action` is `spin`, `done`, or `stop`).

When `action` is `spin`, start a Task subagent **in this session**:

- `subagent_type`: `generalPurpose`
- `environment`: `local` (never cloud)
- `run_in_background`: `false`
- `model`: the JSON `model`
- `resume`: the JSON `resume` string when it is not null (SWE fixes/finalize, QE/PR reformat). Omit it for a new QE round and for the PR agent
- `prompt`: the **full** contents of `promptFile` (Read the file; do not paraphrase)
- `description`: the JSON `label`

The prompt names the mandatory `workdir`. The subagent must run every file, git, and test command there. Do not edit the worktree yourself while the loop runs.

After Task returns:

1. Write the full reply text to `<runDir>/last-reply.txt`.
2. Capture the Task agent id.
3. Re-run the driver with the same story argument and flags, plus `--agent-reply <runDir>/last-reply.txt --agent-id <id>`.
4. Repeat until `action` is `done` or `stop`.

Do not run `cursor-agent`, `spin-agent.sh`, or any Node/tsx runner.

## The merge step

The driver call that processes the PR agent's reply also waits for CI and merges, so it can run for up to `--merge-timeout`. Run it in the background and wait for it to finish; do not start a second one. Pass the same merge options on every driver call.

It exits 5 without merging when CI fails or is cancelled, the branch conflicts or is behind a base that requires it up to date, no checks are reported, or the wait times out (for example, a required review is missing). Report the reason and stop. Do not merge by hand, force, or bypass protection. After the cause is fixed, `--resume` waits again. If new commits landed on the story branch, `--resume` runs another QE round before merging.

Cleanup never discards local work: a worktree with changes, or a branch with unmerged commits, is kept and reported. The remote branch is left to the repository's GitHub settings. The base branch in the main checkout is not pulled.

**Examples:**

```bash
bash scripts/run-story-loop.sh US-07 --dry-run
bash scripts/run-story-loop.sh US-07
bash scripts/run-story-loop.sh US-07 --qe-only --in-place --no-pr
bash scripts/run-story-loop.sh US-07 --resume --max-rounds 5
```

## Setup per repository

The runner works with no config, using only the story's "Done when" section. For standing constraints, copy a config to `<repo>/.story-loop.json`. For the social-channel-building-tool repository use `examples/social-channel-building-tool.story-loop.json`. Config fields, the QE report schema, and how to adapt it are in [reference.md](reference.md).

Install `raise-github-pull-request` next to this skill so the PR agent can use its token scripts. Without it, the PR agent still runs and uses `gh` with `GH_TOKEN` loaded from `.env`.

## Configure each agent

To set the model, persona, or extra instructions per agent, copy [examples/story-loop.agents.yaml](examples/story-loop.agents.yaml) to `<repo>/.story-loop.agents.yaml`. Roles are `swe`, `qe`, and `pr`; every field is optional.

```yaml
agents:
  qe:
    model: cursor-grok-4.6-high
    persona: You are a skeptical quality engineer.
    instructions:
      - Try empty and malformed input.
```

Fields and limits are in [reference.md](reference.md). Check the result with `--dry-run`, which prints the chosen models and prompts.

## Output

Progress streams to stderr. Stdout is one JSON object. Exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Next spin, QE passed (PR merged unless `--no-pr` or `--no-merge`), or round-limit PR opened (`qePassed` is false) |
| 1 | Startup or config error |
| 2 | Run failed mid-flight, QE edited files, or PR failed |
| 3 | QE blocked on a gate (open decision) |
| 4 | Preflight refused the story |
| 5 | QE passed and the PR is open, but it was not merged |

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
[DONE] US-07 did not pass QE after 3 round(s); published with remaining defects
  pull request: https://github.com/org/repo/pull/12
```

## Present Results to User

When the driver ends, report:

1. The exit code and `qePassed`. If `qePassed` is false, say QE did not pass and list remaining defects from the JSON or `.story-loop/runs/<id>/qe-round-N.json`. Never describe those as passed.
2. Round count and, per round, the QE verdict and blocking defects.
3. Any `unverifiable` criteria with the reason.
4. Whether it was merged and the worktree removed (`merged`, `merge.json`). The pull request URL (from `[PR]` or `.story-loop/runs/<id>/pr.json`). If `--no-pr`, say where the work is: branch `story/<id>` and the worktree path, with `git diff <base>..story/<id>` to review.
5. For exit 3, the gate id and what the user must decide. For exit 2, whether QE tampered or the PR failed, and the options: raise `--max-rounds` and `--resume`, fix by hand then `--qe-only`, `--resume` to retry the PR, or stop.

Link each subagent as `[SWE](id)`, `[QE](id)`, `[PR](id)` using the Task agent ids. Do not merge or delete the worktree yourself; only the driver does that. The PR agent pushes the story branch; do not push a second time yourself.

## Rules for the agent running this skill

- Do not edit files in the worktree while the loop runs. The driver and the SWE own it.
- Do not mark the story Done yourself. Only a QE PASS leads to the finalize step. A round-limit PR must not set status Done.
- Do not paraphrase a QE failure away. Show the defects as reported.
- If preflight refuses the story, report the reasons. Do not use `--in-place` or edit the story to get around a gate.
- Do not open the pull request yourself. Start the PR Task agent when the driver asks. Use `--no-pr` only when the user asked not to publish.
- Run `check-keys.sh` before the loop. If it reports `GH_TOKEN` present, do not ask the user about it. If it reports missing, name the variable and stop. Never print, repeat, or request a key value.

## Troubleshooting

- **`GH_TOKEN is not set` / PR agent failed on auth**: the user exports `GH_TOKEN` (classic token, `repo` scope) or adds it to `.env`. Do not run `gh auth login` and do not ask them to paste the token. Run `check-keys.sh` again, then `--resume` to retry the PR.
- **`working tree has uncommitted changes`**: worktree mode starts from HEAD. Commit or stash, or use `--in-place` (with `--allow-dirty` or `--qe-only`).
- **`state already exists`**: use `--resume`, or delete `.story-loop/runs/<id>/` to start over.
- **`QE round N changed tracked files`**: QE broke its read-only rule. Inspect `git diff`, undo, and `--resume`.
- **`QE gave no valid report`**: the raw reply is saved as `qe-round-N.raw.txt`.
- **`PR agent gave no valid report`**: the raw reply is saved as `pr.raw.txt`.
- **Tests inside the worktree fail on missing modules**: the worktree has no `node_modules`. The SWE installs dependencies as part of its work; if QE reports missing tooling, add the install command to `verifyCommands`.
- **Unit tests fail after SWE implements or fixes**: resume the same SWE agent and have it fix the failures. SWE must not finish while a unit test that should pass is failing.
