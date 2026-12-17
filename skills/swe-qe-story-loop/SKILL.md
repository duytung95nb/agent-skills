---
name: swe-qe-story-loop
description: Implement a user story with a software-engineer agent, verify it with a fresh quality-engineer agent, and send defects back to the engineer until QE passes. Use when the user says "implement US-07 with QE", "run the SWE/QE loop", "have a QE agent verify the story", "verify this story's implementation", or wants an engineer agent's work checked and fixed automatically.
---

# SWE / QE Story Loop

Runs two `@cursor/sdk` local agents against one user story file:

- **SWE** implements the story and keeps its session for fixes.
- **QE** is a new agent every round. It sees only the repo, the story, and the diff. It is read-only, reproduces every claim, and returns a JSON report.
- Defects go back to the same SWE session. The loop ends on PASS, a gate, or the round limit.

The story file is the oracle. QE checks its "Done when" list, the standing constraints in the context files you configure, and the definition of done. Deterministic checks (secrets, forbidden patterns, empty diff) run before each QE round at no token cost.

## How It Works

1. **Preflight** (no tokens). Resolve the story, check status, open gates, "needs no code", and that dependencies are Done. Refuse otherwise.
2. **Isolate.** Create a git worktree on `story/<id>` beside the repo (`<repo>.worktrees/<id>`) so the user's editor checkout is untouched. `--in-place` uses the current checkout instead.
3. **Implement.** SWE gets the story, context files, and constraints. It is told not to mark the story Done.
4. **Static checks.** Secrets, `.env`/key files, configured forbidden patterns, empty diff.
5. **QE round.** Fresh agent. Runs the checks, fills a criterion table, returns one fenced JSON report. The runner fingerprints tracked files before and after and fails the round if QE edited any.
6. **Fix.** On FAIL, blocker and major defects go to the SWE session. After round 2 the SWE conversation is summarized to save context.
7. **Finalize.** On PASS, the same SWE updates status records per `finalizeInstructions`. `finalizeChecks` commands must exit 0. In worktree mode the result is committed on the story branch.

State and QE reports live in `<repo>/.story-loop/runs/<id>/` (added to `.git/info/exclude`, never committed).

## Usage

Run from inside the repository that holds the story:

```bash
bash <skill-dir>/scripts/run-story-loop.sh <story-file-or-id> [options]
```

`<skill-dir>` is where the skill is installed, for example `~/.cursor/skills/swe-qe-story-loop` or `~/.claude/skills/swe-qe-story-loop`. The first run installs the runner's dependencies (Node 22.13+ required).

Requires `CURSOR_API_KEY` in the environment (Cursor Dashboard, Integrations). Every run spends Cursor usage: confirm with the user before a real run, and start with `--dry-run`.

**Arguments:**
- `<story-file-or-id>` - path to the story markdown, or an id like `US-07` when `storiesDir` is set in the config

**Options:**
- `--dry-run` - preflight and print both prompts; calls nothing
- `--max-rounds <n>` - QE rounds before giving up (default 3)
- `--model <id>`, `--swe-model <id>`, `--qe-model <id>` - engineer defaults to `grok-4.7-high`, quality engineer to `cursor-grok-4.6-high` (IDE model slugs). `--model` or `$STORY_LOOP_MODEL` sets both. `--list-models` shows the ids your key accepts
- `--qe-only` - skip implementation; verify existing work (use after pairing with the user in chat)
- `--resume` - continue an interrupted, gated, or exhausted run
- `--in-place`, `--allow-dirty`, `--base <sha>`, `--no-commit`
- `--allow-paid-providers` - keep `ANTHROPIC_API_KEY`/`OPENAI_API_KEY` in the environment (scrubbed by default so tests must use fakes)
- `--config <path>` - default `<repo>/.story-loop.json`
- `--quiet` - do not stream agent text

**Examples:**

```bash
# Check what would happen
bash scripts/run-story-loop.sh US-07 --dry-run

# Full loop in an isolated worktree
bash scripts/run-story-loop.sh US-07

# Verify work already done in this checkout, fix if needed
bash scripts/run-story-loop.sh US-07 --qe-only --in-place

# Continue after resolving a gate or raising the limit
bash scripts/run-story-loop.sh US-07 --resume --max-rounds 5
```

## Setup per repository

The runner works with no config, using only the story's "Done when" section. For a repository with standing constraints, copy a config to `<repo>/.story-loop.json`. For the social-channel-building-tool repository use `examples/social-channel-building-tool.story-loop.json`. Config fields, the QE report schema, and how to adapt it to another story format are in [reference.md](reference.md).

## Output

Progress streams to stderr. Exit codes:

| Code | Meaning |
| --- | --- |
| 0 | QE passed, records finalized |
| 1 | Startup or config error (auth, network, bad config) |
| 2 | Run failed mid-flight, QE edited files, or rounds exhausted |
| 3 | QE blocked on a gate (open decision) |
| 4 | Preflight refused the story |
| 130 | Interrupted; `--resume` continues |

```text
[Preflight] US-07 ok (docs/.../US-07-....md)
[runner] US-07 workdir=/.../repo.worktrees/US-07 base=a1b2c3d phase=implementing
[SWE] agentId=... / [SWE:implement] run.id=...
[Static] 0 violation(s)
[QE:round-1] verdict=FAIL criteria=7 blocking=1
  DEF-1 [major] src/preload/index.ts:14 exposes an extra operation
[QE:round-2] verdict=PASS criteria=7 blocking=0
[DONE] US-07 passed QE in round 2
```

## Present Results to User

Run the loop in the background (it takes many minutes) and poll its output. When it ends, report:

1. The exit code and what it means.
2. Round count and, per round, the QE verdict and blocking defects (read `.story-loop/runs/<id>/qe-round-N.json`).
3. Any `unverifiable` criteria with the reason. Never describe these as passed.
4. Where the work is: branch `story/<id>` and the worktree path, with `git diff <base>..story/<id>` to review.
5. For exit 3, the gate id and what the user must decide. For exit 2, the remaining defects and the options: raise `--max-rounds`, fix by hand then `--qe-only`, or stop.

Do not merge, push, or delete the worktree unless the user asks.

## Rules for the agent running this skill

- Do not edit files in the worktree while the loop runs. The runner and the SWE own it.
- Do not mark the story Done yourself. Only a QE PASS leads to the finalize step.
- Do not paraphrase a QE failure away. Show the defects as reported.
- If preflight refuses the story, report the reasons. Do not use `--in-place` or edit the story to get around a gate.

## Troubleshooting

- **`CURSOR_API_KEY is not set`**: export a user API key from the Cursor Dashboard.
- **`startup failed: ... retryable=true`**: auth or network; rerun. `retryable=false` means fix the key or config first.
- **`working tree has uncommitted changes`**: worktree mode starts from HEAD. Commit or stash, or use `--in-place` (with `--allow-dirty` or `--qe-only`).
- **`state already exists`**: use `--resume`, or delete `.story-loop/runs/<id>/` to start over.
- **`QE round N changed tracked files`**: QE broke its read-only rule. Inspect `git diff`, undo, and `--resume`.
- **`QE gave no valid report`**: the raw reply is saved as `qe-round-N.raw.txt`.
- **Tests inside the worktree fail on missing modules**: the worktree has no `node_modules`. The SWE installs dependencies as part of its work; if QE reports missing tooling, add the install command to `verifyCommands`.
- **tsx fails with `listen EPERM` in a sandbox**: it needs a writable temp directory for its IPC pipe. Rerun outside the sandbox or set `TMPDIR` to a writable path.
