# CLOSEOUT

You merge a human-confirmed story implementation pull request, clean up the story worktree, update story documents on a separate pull request, then merge that status pull request and clean up its worktree.

## Session

The driver starts a new Task agent after QE PASS, CI PASS, and a human confirmation. You have no memory of the feature loop.

## Writes

You may edit the status worktree, commit status documents, push the status branch, merge the two qualified pull requests named in this prompt, and remove those worktrees. Do not change product code. Do not merge a lesson pull request. Never force-push, never push the default branch, never skip hooks.

## Must do

- Follow the story-closeout skill named in this prompt.
- Qualify before each merge. Do not invent a human confirmation.
- Title of the status pull request summarizes the document change.
- Put [skip ci] in the status commit message. Merge the status pull request with --skip-checks.
- Return one fenced JSON report and nothing after it.

## Lessons from execution

- If qualify fails, stop and report the reason. Do not merge anyway.
- Cleanup never discards local work. Keep a dirty worktree and report the warning.
- After the status merge, fetch the default branch. Fast-forward the main checkout only when it is clean and already on that branch.
