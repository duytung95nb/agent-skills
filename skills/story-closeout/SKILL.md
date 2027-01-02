---
name: story-closeout
description: Merge a qualified user-story implementation pull request, clean up the story worktree, update story status in the asset repository on a separate pull request, then merge that status pull request and clean up its worktree. Use when the SWE/QE story loop has QE PASS and CI PASS and a human confirmed the merge, or when the user says "close out US-07", "merge the story PR and mark it Done", or "clean up the story worktree after merge".
---

# Story Closeout

Merge a human-confirmed story implementation pull request, remove the story worktree, update the story documents on a separate branch, merge that status pull request, and clean up the status worktree.

You (this chat, or the CLOSEOUT Task agent started by `swe-qe-story-loop`) follow this skill. Bash scripts do key checks, qualify, merge, worktree cleanup, and default-branch sync. Do not invent a human yes. Do not merge a lesson pull request.

## How It Works

1. **Keys** (no tokens). `check-keys.sh` confirms `GH_TOKEN`. It prints presence and source only.
2. **Qualify** the implementation pull request. Refuse unless QE passed, CI passed, a human confirmed, the head SHA is the verified commit, and the worktree is clean.
3. **Merge** the implementation pull request. Wait until GitHub reports it mergeable. Use `--match-head-commit`. Never `--admin`.
4. **Clean up** the story worktree and local `story/<id>` branch. Keep them if local work would be lost.
5. **Status worktree.** Fetch the default branch and create `<repo>.worktrees/status-<id>` on `story-status/<id>`.
6. **Review and update** story documents in that worktree using `finalizeInstructions` from `.story-loop.json` and evidence from the QE report. Run `finalizeChecks`. Commit with `[skip ci]` in the message so GitHub Actions does not start. Open a status pull request with `raise-github-pull-request`. The title summarizes the document change.
7. **Merge the status pull request** with `--skip-checks`. Do not wait for status-PR CI. If merge is blocked by review, required checks, or conflicts, stop and report.
8. **Clean up** the status worktree, then fetch the default branch. Fast-forward the main checkout only when it is clean and already on that branch. Otherwise tell the user to pull before the next story.

## Usage

Run from inside the asset repository that holds the story. `<skill-dir>` is where this skill is installed, for example `~/.cursor/skills/story-closeout`.

```bash
bash <skill-dir>/scripts/check-keys.sh
bash <skill-dir>/scripts/qualify-pr.sh --repo <repo> --url <pr-url> --sha <verified-sha> --story-id US-07 --qe-passed true --ci-passed true --human-confirmed true --workdir <story-worktree> --branch story/US-07
python3 <skill-dir>/scripts/merge.py --repo <repo> --url <pr-url> --sha <verified-sha>
bash <skill-dir>/scripts/cleanup-worktree.sh --repo <repo> --workdir <story-worktree> --branch story/US-07 --merged-sha <verified-sha>
bash <skill-dir>/scripts/prepare-status-worktree.sh --repo <repo> --story-id US-07
```

Python 3, `git`, and `gh` are required. Merging needs `GH_TOKEN` in the environment or in `.env` / `.env.local`. Do not run `gh auth login`. The scripts load the token themselves and never print it.

When `swe-qe-story-loop` starts a CLOSEOUT agent, that agent runs this skill. The parent chat does not merge by hand.

**Arguments for qualify-pr.sh:**
- `--repo` - asset repository root
- `--url` - pull request URL
- `--sha` - commit that must be the GitHub head. For the implementation pull request this is the QE-verified commit. For the status pull request this is the status worktree HEAD after the document commit
- `--story-id` - story id such as `US-07`
- `--qe-passed true|false` - must be `true`
- `--ci-passed true|false` - must be `true` for the implementation pull request. The status pull request may pass `false` here; status merge uses `--skip-checks`
- `--human-confirmed true|false` - must be `true`. For the status pull request, the original human confirmation of closeout is enough
- `--workdir` - worktree that must match `--sha` and be clean
- `--branch` - expected head branch
- `--kind implementation|status` - default `implementation`

**merge.py:**
- `--method squash|merge|rebase` - default `squash`
- `--timeout <seconds>` - default 1800
- `--allow-no-checks` - only when the user says the repository has no CI
- `--skip-checks` - do not wait for CI. Use this on the status pull request. Do not use it on the implementation pull request

**Examples:**

```bash
bash scripts/check-keys.sh --repo .
bash scripts/qualify-pr.sh --repo . --url https://github.com/org/repo/pull/12 --sha a1b2c3d --story-id US-07 --qe-passed true --ci-passed true --human-confirmed true --workdir ../repo.worktrees/US-07 --branch story/US-07
python3 scripts/merge.py --repo . --url https://github.com/org/repo/pull/12 --sha a1b2c3d --method squash
bash scripts/prepare-status-worktree.sh --repo . --story-id US-07
python3 scripts/merge.py --repo . --url https://github.com/org/repo/pull/13 --sha e4f5g6h --skip-checks
```

## Status document updates

Work only in the status worktree. Touch only status and documentation records named by `finalizeInstructions`. Do not change product code.

Default when `.story-loop.json` has no `finalizeInstructions`:

```text
Set the story status to Done in {{storyFile}}, and update every other place that records that status. Do not change scope.
```

Replace `{{storyFile}}` and `{{storyId}}`. Follow repository rules in the configured context files (index table, counts, graph, implementation notes) when those files exist. Use only evidence from the QE report and test runs.

After edits, run every `finalizeChecks` command in the status worktree. Each must exit 0.

Commit with `[skip ci]` in the message, for example `US-07: mark story Done [skip ci]`. Do not put `[skip ci]` on the implementation branch.

Then raise the status pull request:

```bash
bash <raise-skill>/scripts/gather-pr-context.sh
bash <raise-skill>/scripts/git-with-token.sh push -u origin HEAD
```

Follow `raise-github-pull-request` for title and body. The title summarizes the document change. Do not mark a story Done on a round-limit implementation branch.

Qualify the status pull request with `--kind status`. Pass the status worktree HEAD as `--sha`. Merge it with `merge.py --skip-checks`. Then clean up `story-status/<id>`.

## Output

Scripts write progress to stderr and one JSON object to stdout.

Qualify:

```json
{ "ok": true, "reason": null, "url": "https://github.com/org/repo/pull/12", "sha": "a1b2c3d", "alreadyMerged": false }
```

Merge:

```json
{ "merged": true, "sha": "a1b2c3d" }
```

Cleanup:

```json
{ "worktreeRemoved": true, "branchDeleted": true, "warnings": [] }
```

The CLOSEOUT agent ends its reply with one fenced `json` block:

```json
{
  "storyId": "US-07",
  "status": "done | failed",
  "implementationPrUrl": "https://github.com/org/repo/pull/12",
  "implementationMerged": true,
  "storyWorktreeRemoved": true,
  "statusPrUrl": "https://github.com/org/repo/pull/13",
  "statusPrMerged": true,
  "statusWorktreeRemoved": true,
  "error": "only for failed"
}
```

`done` requires both pull requests merged. `failed` must include `error`.

## Present Results to User

When closeout finishes, report:

1. Whether the implementation pull request merged, and its URL.
2. Whether the story worktree and local story branch were removed, or kept with the warning.
3. The status pull request URL, whether it merged, and which documents changed.
4. Whether the status worktree was removed.
5. Whether the default branch was fast-forwarded, or that the user must `git pull` before the next story.
6. If closeout failed, the step, the error, and that `--resume --confirm-merge` retries after the cause is fixed.

Do not merge a lesson pull request. Do not force-push. Do not push the default branch. Do not skip hooks.

## Rules

- Merge only after qualify succeeds.
- Never merge a round-limit pull request (`qePassed` is false).
- Never merge a lesson pull request (`crew/lessons-*`).
- Never invent a human confirmation.
- Load `GH_TOKEN` through the scripts. Do not print it. Do not run `gh auth login`.
- Cleanup never discards local work. A dirty worktree or a branch with unmerged commits is kept.
- The remote branch is left to the repository's GitHub settings.

## Troubleshooting

- **`GH_TOKEN is not set`**: export `GH_TOKEN` (classic token, `repo` scope) or add it to `.env`. Do not run `gh auth login`.
- **`a human has not confirmed the merge`**: wait for the user to confirm in this chat, then `--resume --confirm-merge` on the story loop.
- **`QE did not pass`**: stop. A round-limit pull request stays open.
- **`the worktree has uncommitted changes`**: commit or discard them in that worktree, then retry.
- **`GitHub head is not the verified commit`**: the branch moved after QE. Re-run QE before merging.
- **`merge is blocked by ...`**: a required review or protection rule is missing. Stop. Do not bypass protection. If required checks never ran because of `[skip ci]`, stop and report that.
- **`no CI checks reported`**: wait, or pass `--allow-no-checks` only when the user says the repository has none. Status pull requests use `--skip-checks` instead.
- **`worktree kept`**: leftover files blocked `git worktree remove`. Inspect and retry. Do not `worktree remove --force`.
- **Status worktree on the wrong branch**: remove the leftover worktree only when it is clean, then prepare again.
- **Default branch was not pulled**: run `git pull --ff-only` on a clean checkout of that branch before the next story, so preflight can see Done.
