# story-closeout reference

## Qualify

`scripts/qualify-pr.sh` prints `{ok, reason, url, sha, alreadyMerged}`. Exit 1 when `ok` is false.

Refuse when:

| Condition | Reason |
| --- | --- |
| `--qe-passed` is not `true` | round-limit pull requests are never merged |
| `--kind implementation` and `--ci-passed` is not `true` | CI is not green |
| `--human-confirmed` is not `true` and `--auto-closeout` is not `true` | merge waits for a person unless the user asked to close out automatically |
| worktree is dirty (except `.story-loop/`) | local work would be mixed into merge |
| worktree HEAD is not `--sha` | QE did not see this commit |
| GitHub head is not `--sha` | the pull request moved |
| pull request is a draft or not open, unless already merged at `--sha` | nothing to merge |
| implementation head is not `story/<id>` (or `--branch`) | wrong pull request |
| status head is not `story-status/<id>` | wrong pull request |

`--kind status` uses the status branch name. Human confirmation of closeout, or an automatic-closeout request, covers the status merge. `--sha` for that qualify is the status worktree HEAD after the document commit, not the implementation commit. `--auto-closeout` defaults to `false`.

## Merge

`scripts/merge.py` polls `gh pr view` every 30 seconds (`$STORY_LOOP_MERGE_INTERVAL`).

| Requirement | Otherwise |
| --- | --- |
| PR is open and not a draft | stop |
| No conflicts, not behind a base that requires up to date | stop |
| Latest run of every check, required or not, is success, neutral, or skipped | failed: stop. Running: wait. `--skip-checks` ignores this row |
| At least one check exists | wait 120 seconds (`$STORY_LOOP_CHECKS_GRACE`), then stop unless `--allow-no-checks`. `--skip-checks` ignores this row |
| GitHub head is `--sha` | wait |
| `mergeable`, and not blocked by branch protection | wait |

All of it must hold on two polls in a row. The merge uses `--match-head-commit`, and never `--admin`. With a merge queue, the script waits until the PR is actually merged.

The implementation pull request waits for checks. The status pull request is committed with `[skip ci]` and merged with `--skip-checks`, so closeout does not wait for status-PR CI. `--skip-checks` still requires the head SHA, mergeability, and no branch-protection block. If required checks never ran, GitHub may leave the merge blocked; closeout stops and reports. If merge is blocked by review or conflicts, closeout stops and reports.

## Cleanup

`scripts/cleanup-worktree.sh` runs `git worktree remove` without `--force`, then `git worktree prune`. If the worktree has changes, it is kept. If the local or remote branch tip is not `--merged-sha`, that branch is kept. Squash and rebase merges still delete the local branch with `git branch -D` when the tip matches, because git otherwise treats the branch as unmerged. When the remote tip matches, cleanup deletes `origin/<branch>` with `git push origin --delete` and drops `refs/remotes/origin/<branch>`. A remote branch that GitHub already deleted counts as cleaned up. Cleanup never deletes the default branch or a `crew/lessons-*` branch. An `--in-place` checkout (`workdir` equals `repo`) is never removed, and its local branch is kept; the remote branch is still deleted when the tip matches.

## Status worktree

`scripts/prepare-status-worktree.sh` fetches the default branch and creates:

```text
<repo>.worktrees/status-<id>/   branch story-status/<id>
```

That path is distinct from `<repo>.worktrees/<id>/` (`story/<id>`) and `<repo>.worktrees/lessons-<id>/` (`crew/lessons-<id>`). The script refuses to leave the worktree on the default branch, the story branch, or the lesson branch.

## Default branch sync

`scripts/sync-base.sh` fetches the default branch after the status merge. It runs `git pull --ff-only` only when the main checkout is clean and already on that branch. Otherwise it reports that the user must pull before the next story, so preflight can see Done.

## Closeout report

The CLOSEOUT agent ends with one fenced `json` block. `done` requires `implementationMerged` and `statusPrMerged` true. `failed` requires `error`.

QE evidence for status updates is the latest `report.json` under `<repo>/.story-loop/runs/<id>/agents/qe/`. Older runs may still keep `qe-round-N.json` at the run root. The CLOSEOUT reply and report live under `agents/closeout/<nn>-run/`.
