#!/usr/bin/env python3
"""Wait for CI and mergeability, merge the pull request, then remove the worktree.

Progress goes to stderr. Stdout is one JSON object. Exit 0 once the pull
request is merged, 1 when it was not merged. The token is never printed.
"""
import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

PASSED = {"SUCCESS", "NEUTRAL", "SKIPPED"}
RUNNING = {"", "PENDING", "EXPECTED", "QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED"}
VIEW_FIELDS = "state,isDraft,mergeable,mergeStateStatus,headRefOid,reviewDecision,statusCheckRollup"
MAX_VIEW_ERRORS = 5


class Blocked(Exception):
    pass


def log(message):
    print(f"[Merge] {message}", file=sys.stderr, flush=True)


def token_env(repo):
    env = dict(os.environ, GH_PROMPT_DISABLED="1")
    env.pop("GITHUB_TOKEN", None)  # gh would otherwise fall back to it
    token = env.get("GH_TOKEN")
    for name in (".env", ".env.local"):
        path = Path(repo) / name
        if token or not path.is_file():
            continue
        found = {}
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            key, sep, value = line.strip().partition("=")
            key = key[7:].strip() if key.startswith("export ") else key.strip()
            value = value.strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            if sep and value:
                found.setdefault(key, value)
        token = found.get("GH_TOKEN")
    if not token:
        # Without it gh would silently use a saved login.
        raise Blocked("GH_TOKEN is not set")
    env["GH_TOKEN"] = token
    return env


def run(args, cwd, env=None):
    return subprocess.run(args, cwd=cwd, env=env, capture_output=True, text=True)


def check_states(rollup):
    """Latest result per check, split into (failed, pending, total)."""
    latest = {}
    for item in sorted(rollup or [], key=lambda c: c.get("startedAt") or ""):
        name = item.get("name") or item.get("context") or "?"
        latest[(item.get("workflowName") or "", name)] = item
    failed, pending = [], []
    for (_, name), item in latest.items():
        if "state" in item:  # commit status
            result = item.get("state") or ""
        elif item.get("status") == "COMPLETED":  # check run
            result = item.get("conclusion") or ""
        else:
            result = item.get("status") or ""
        if result in RUNNING:
            pending.append(name)
        elif result not in PASSED:
            failed.append(f"{name} ({result.lower()})")
    return failed, pending, len(latest)


def wait_and_merge(args, env):
    start = time.monotonic()
    interval = float(os.environ.get("STORY_LOOP_MERGE_INTERVAL", "30"))
    grace = float(os.environ.get("STORY_LOOP_CHECKS_GRACE", "120"))
    errors = green = 0
    requested = False
    reason = last = ""
    while True:
        view = run(["gh", "pr", "view", args.url, "--json", VIEW_FIELDS], args.repo, env)
        if view.returncode:
            errors += 1
            reason = "cannot read the pull request: " + view.stderr.strip()
            if errors >= MAX_VIEW_ERRORS:
                raise Blocked(reason)
        else:
            errors = 0
            pr = json.loads(view.stdout)
            if pr["state"] == "MERGED":
                return pr["headRefOid"]
            if pr["state"] != "OPEN":
                raise Blocked("the pull request was closed without merging")
            if pr.get("isDraft"):
                raise Blocked("the pull request is a draft")
            if pr.get("mergeable") == "CONFLICTING" or pr.get("mergeStateStatus") == "DIRTY":
                raise Blocked("the branch has merge conflicts with the base branch")
            if pr.get("mergeStateStatus") == "BEHIND":
                raise Blocked("the base branch requires this branch to be up to date; update it")
            failed, pending, total = check_states(pr.get("statusCheckRollup"))
            if failed:
                raise Blocked("CI failed: " + ", ".join(failed))
            waited = time.monotonic() - start
            ready = False
            if pr["headRefOid"] != args.sha:
                reason = f"waiting for GitHub head to be the verified commit {args.sha[:7]}"
            elif pending:
                reason = "waiting for CI: " + ", ".join(pending)
            elif not total and waited < grace:
                reason = "waiting for CI checks to appear"
            elif not total and not args.allow_no_checks:
                raise Blocked("no CI checks reported; pass --allow-no-checks if this repository has none")
            elif pr.get("mergeable") != "MERGEABLE":
                reason = "waiting for GitHub to compute mergeability"
            elif pr.get("mergeStateStatus") == "BLOCKED":
                review = pr.get("reviewDecision") or "a branch protection rule"
                reason = f"merge is blocked by {review.lower().replace('_', ' ')}"
            else:
                ready = True
                reason = "waiting for the merge to complete" if requested else "confirming checks are green"
            # Two green polls in a row, so a late-registering workflow is not missed.
            green = green + 1 if ready else 0
            if green >= 2 and not requested:
                log(f"merging ({args.method})")
                merge = run(["gh", "pr", "merge", args.url, f"--{args.method}",
                             "--match-head-commit", args.sha], args.repo, env)
                if merge.returncode:
                    raise Blocked("gh pr merge failed: " + merge.stderr.strip())
                requested = True
                continue
        if time.monotonic() - start >= args.timeout:
            raise Blocked(f"timed out after {args.timeout}s; {reason}")
        if reason != last:
            log(reason)
            last = reason
        time.sleep(interval)


def cleanup(args, merged_sha):
    """Remove the story worktree and local branch. Never forces away local work."""
    result = {"worktreeRemoved": False, "branchDeleted": False, "warnings": []}
    if not args.branch or Path(args.workdir).resolve() == Path(args.repo).resolve():
        return result
    if Path(args.workdir).is_dir():
        removed = run(["git", "worktree", "remove", args.workdir], args.repo)
        if removed.returncode:
            result["warnings"].append("worktree kept: " + removed.stderr.strip())
            return result
    result["worktreeRemoved"] = True
    tip = run(["git", "rev-parse", "--verify", "--quiet", f"refs/heads/{args.branch}"], args.repo)
    if tip.returncode:
        result["branchDeleted"] = True
    elif tip.stdout.strip() != merged_sha:
        result["warnings"].append(f"branch {args.branch} kept: it has commits that were not merged")
    else:
        # -D because a squash or rebase merge leaves the branch "unmerged" to git.
        deleted = run(["git", "branch", "-D", args.branch], args.repo)
        result["branchDeleted"] = not deleted.returncode
        if deleted.returncode:
            result["warnings"].append("branch kept: " + deleted.stderr.strip())
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("repo", "workdir", "url", "sha"):
        parser.add_argument(f"--{name}", required=True)
    parser.add_argument("--branch", default="")
    parser.add_argument("--method", choices=("squash", "merge", "rebase"), default="squash")
    parser.add_argument("--timeout", type=int, default=1800)
    parser.add_argument("--allow-no-checks", action="store_true")
    args = parser.parse_args()
    try:
        merged_sha = wait_and_merge(args, token_env(args.repo))
    except (Blocked, OSError, ValueError, KeyError) as error:
        json.dump({"merged": False, "error": str(error)}, sys.stdout)
        sys.exit(1)
    log("merged")
    result = cleanup(args, merged_sha)
    for warning in result["warnings"]:
        log(warning)
    json.dump(dict(result, merged=True), sys.stdout)


if __name__ == "__main__":
    main()
