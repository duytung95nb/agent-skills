---
name: raise-github-pull-request
description: Open a GitHub pull request for the current branch with the GitHub CLI, authenticating with a GitHub token (GH_TOKEN) instead of gh auth login. Use when the user asks to raise, open, or create a pull request, says "open a PR", "raise a PR", "create a PR", or "gh pr create".
---

# Raise a GitHub Pull Request

Open a pull request on GitHub for the work in the current checkout. Use `gh` for every GitHub operation. Authenticate with a GitHub token. Do not run `gh auth login`.

Run this only when the user asked to raise, open, or create a pull request. Pushing the branch is part of that request. Do not push while implementing a feature the user has not asked to publish.

## Authenticate with a token

`gh` and `git` read `GH_TOKEN` from the environment. A token takes precedence over any saved `gh` login, including an expired keyring session.

The scripts load it themselves and never print it. Resolution order:

1. `GH_TOKEN` already in the environment
2. `GITHUB_TOKEN` in the environment, copied to `GH_TOKEN`
3. `GH_TOKEN` or `GITHUB_TOKEN` in the repository `.env` or `.env.local`

If `gh.ok` is false because no token is set, ask the user to set `GH_TOKEN`. A classic token needs the `repo` scope. Create one at https://github.com/settings/tokens. Do not tell them to run `gh auth login` or `gh auth setup-git`.

Never write the token into a command, a remote URL, the pull request body, or any file other than an existing `.env`. Do not run these scripts with shell tracing (`bash -x`, `set -x`), and do not pass `--show-token` to `gh`.

## How It Works

1. **Gather** read-only context (branch, base, commits, dirty files, existing PR, auth).
2. **Stop** when a PR would be empty, would publish secrets, would push the default branch, or would need a force-push.
3. **Commit** uncommitted work only when it belongs in the pull request the user asked for.
4. **Branch** off the default branch when HEAD is the default branch.
5. **Draft** the title and body from every commit since the base, not only the latest.
6. **Push** with upstream set, then **create** the pull request.
7. **Return** the pull request URL.

## Usage

Run from anywhere inside the repository the pull request is for. `<skill-dir>` is where this skill is installed, for example `~/.cursor/skills/raise-github-pull-request`.

```bash
bash <skill-dir>/scripts/gather-pr-context.sh
```

The script prints one JSON object to stdout and does not fetch, commit, push, or change git config. `gh.source` says where the token came from (`environment`, `.env`, or `.env.local`). `gh.login` is the GitHub user the token belongs to.

If `base_ref` is null, fetch the default branch and run it again:

```bash
bash <skill-dir>/scripts/git-with-token.sh fetch origin <default_branch>
```

When the JSON is not enough to describe the change, read the patch:

```bash
git diff <base_ref>...HEAD
git diff
```

## Decide

Use the JSON. Stop on the first matching row.

| Condition | Action |
| --- | --- |
| `gh.ok` is false | Stop. Report `gh.error`. If the token is missing or rejected, the user sets a new `GH_TOKEN`. Do not run `gh auth login`. |
| `sensitive_in_diff` is non-empty | Stop. Those paths are already in the commits that would be pushed. |
| `remote_url` is null | Stop. The checkout has no `origin` remote. |
| `detached` is true | Stop. Ask for a branch name. |
| `diverged` is true | Stop. Report `ahead` and `behind`. Do not force-push. |
| `commits` is empty and `status` is empty | Stop. There is nothing to raise. |
| `existing_pr.state` is `OPEN` | Do not create a second pull request. Push if `ahead` is greater than 0, then return `existing_pr.url`. |
| `on_default_branch` is true | Create a new branch before pushing. Do not push the default branch. |
| `base_ref` is null | Fetch the default branch and gather again. |

A sensitive path that appears only in `status` stays unstaged. An untracked `.env` that holds `GH_TOKEN` is that case: leave it out of the commit and continue.

`behind` greater than 0 with `ahead` of 0 means the remote moved. Update with `bash <skill-dir>/scripts/git-with-token.sh pull --ff-only`, then continue. If that fails, stop.

## Commit uncommitted work

Lines in `status` are not on the branch, so a push will omit them.

Commit them when the user asked to commit, or when they asked to raise a pull request of the current work and those files are that work. If the files look unrelated to the request, list them and ask before committing.

When committing:

- Inspect `git status`, `git diff`, and `git log -8 --oneline` before staging.
- Stage named paths only. Do not use `git add .` or `git add -A`.
- Match the repository's commit message style. Write the message through a heredoc.
- Do not commit anything in `sensitive_paths` (`.env`, credentials, keys). `.env.example` is fine. A `.env` that only stores `GH_TOKEN` stays untracked.
- Do not update git config, skip hooks, or amend a commit you did not just create in this session.

## Branch

When `on_default_branch` is true:

```bash
git checkout -b <type>/<short-slug>
```

Take the prefix from existing local branches when the repo uses one (`feat/`, `fix/`). Otherwise use a short slug alone. The new branch still points at the same commits as the local default branch. Leave the default branch as it is.

## Draft the pull request

Read every entry in `commits` and the full diff. The title and body describe the whole branch since `base_ref`.

- Title: imperative, about why the change exists, under 72 characters. Mirror `recent_pr_titles` when that list is non-empty.
- Body: a heredoc so Markdown is preserved. Summary bullets state what changed and why. Test plan items are real checks for this diff.

```bash
bash <skill-dir>/scripts/gh-with-token.sh pr create --base "<default_branch>" --title "<title>" --body "$(cat <<'EOF'
## Summary
- <what changed and why>

## Test plan
- [ ] <a check a reviewer can run>

EOF
)"
```

Add `--draft` when the user asked for a draft. Add `--reviewer` or `--label` only for people or labels the user named. Do not put secrets, tokens, or local absolute paths in the title or body.

## Push, then create

Push first so the head branch exists on the remote. This uses `GH_TOKEN` for an HTTPS credential and rewrites an SSH remote for this command only. It does not change git config, and it refuses to push the default branch or to force-push.

```bash
bash <skill-dir>/scripts/git-with-token.sh push -u origin HEAD
```

Both commands need network access to GitHub. If the sandbox blocks them, rerun them with network access. Do not put the token in the remote URL.

If a pull request is already open, skip `gh-with-token.sh pr create` and return its URL after the push.

## Present Results to User

Reply with the pull request URL first, then one sentence on what the branch contains. If you stopped, name the condition and the single next step.

## Rules

- Never update git config.
- Never force-push, hard-reset, or skip hooks.
- Never merge the pull request.
- Never push the default branch in order to open a pull request.
- Never create a pull request that contains only part of the branch's commits since the base. Say so if you need a smaller pull request; that is a split, not this skill.

## Troubleshooting

- **`GH_TOKEN is not set`**: the user exports `GH_TOKEN` or adds it to `.env`. Do not run `gh auth login`.
- **`Bad credentials` / HTTP 401**: the token was sent and GitHub rejected it. The user replaces `GH_TOKEN`. Do not fall back to a saved `gh` login.
- **Push rejected (non-fast-forward)**: report the rejection. Do not force-push.
- **`gh` cannot see the repository**: report `gh.repo_error` or the command's stderr. Permission or the wrong `origin` is the usual cause.
- **Default branch is not `main`**: `--base` is `default_branch` from the JSON.
- **Gather script says `not inside a git repository`**: run it from the project the user wants published.
