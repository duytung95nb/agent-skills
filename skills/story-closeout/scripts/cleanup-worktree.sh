#!/bin/bash
# Remove a story or status worktree, its local branch, and its remote branch.
# Never forces away local work. Prints one JSON object on stdout.
#
# Usage: cleanup-worktree.sh --repo <path> --workdir <path> [--branch <name>] [--merged-sha <sha>]
set -euo pipefail

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

REPO=""
WORKDIR=""
BRANCH=""
MERGED_SHA=""

usage() {
  echo "usage: cleanup-worktree.sh --repo <path> --workdir <path> [--branch <name>] [--merged-sha <sha>]" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --workdir) WORKDIR="${2:-}"; shift 2 ;;
    --branch) BRANCH="${2:-}"; shift 2 ;;
    --merged-sha) MERGED_SHA="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "error: unknown argument $1" >&2; usage ;;
  esac
done

[ -n "$REPO" ] && [ -n "$WORKDIR" ] || usage

python3 - "$REPO" "$WORKDIR" "$BRANCH" "$MERGED_SHA" "$SCRIPT_DIR" <<'PY'
import json, subprocess, sys
from pathlib import Path

repo, workdir, branch, merged_sha, script_dir = sys.argv[1:6]
result = {
    "worktreeRemoved": False,
    "branchDeleted": False,
    "remoteBranchDeleted": False,
    "warnings": [],
}

def run(args, cwd):
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True)

def git_auth(args, cwd):
    tokened = run(["bash", str(Path(script_dir) / "git-with-token.sh"), *args], cwd)
    if tokened.returncode == 0:
        return tokened
    plain = run(["git", *args], cwd)
    return plain if plain.returncode == 0 else tokened

def log(message):
    print(f"[Cleanup] {message}", file=sys.stderr, flush=True)

def warn(message):
    result["warnings"].append(message)
    log(message)

def emit(code=0):
    json.dump(result, sys.stdout, indent=2)
    print()
    sys.exit(code)

def resolve_sha(rev):
    if not rev:
        return ""
    resolved = run(["git", "rev-parse", "--verify", "--quiet", rev], repo)
    return resolved.stdout.strip() if resolved.returncode == 0 else rev.strip()

def sha_matches(tip, expected):
    if not expected:
        return True
    tip = (tip or "").strip()
    expected = expected.strip()
    if not tip:
        return False
    return tip == expected or tip.startswith(expected) or expected.startswith(tip)

def default_branch():
    ref = run(["git", "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], repo)
    if ref.returncode == 0 and ref.stdout.strip():
        return ref.stdout.strip().removeprefix("refs/remotes/origin/")
    if run(["git", "rev-parse", "--verify", "--quiet", "origin/main"], repo).returncode == 0:
        return "main"
    if run(["git", "rev-parse", "--verify", "--quiet", "origin/master"], repo).returncode == 0:
        return "master"
    current = run(["git", "rev-parse", "--abbrev-ref", "HEAD"], repo)
    name = current.stdout.strip()
    return name if name and name != "HEAD" else ""

def listed_worktrees():
    listed = run(["git", "worktree", "list", "--porcelain"], repo)
    paths = set()
    for line in listed.stdout.splitlines():
        if line.startswith("worktree "):
            paths.add(str(Path(line[len("worktree "):]).resolve()))
    return paths

def prune_worktrees():
    run(["git", "worktree", "prune"], repo)

def remote_tip(name):
    listed = git_auth(["ls-remote", "--heads", "origin", f"refs/heads/{name}"], repo)
    if listed.returncode:
        return None, listed.stderr.strip() or listed.stdout.strip()
    for line in listed.stdout.splitlines():
        sha, _, ref = line.partition("\t")
        if ref.strip() == f"refs/heads/{name}":
            return sha.strip(), None
    return "", None

def drop_remote_tracking(name):
    run(["git", "update-ref", "-d", f"refs/remotes/origin/{name}"], repo)

repo_path = Path(repo).resolve()
workdir_path = Path(workdir).resolve()
merged_full = resolve_sha(merged_sha)
protected = {default_branch(), "main", "master"}
protected.discard("")

if branch and (branch in protected or branch.startswith("crew/lessons-")):
    warn(f"branch {branch} kept: refusing to delete a protected branch")
    emit(0)

if workdir_path == repo_path:
    warn("in-place checkout kept")
else:
    if workdir_path.is_dir():
        removed = run(["git", "worktree", "remove", str(workdir_path)], repo)
        if removed.returncode:
            warn("worktree kept: " + removed.stderr.strip())
            emit(0)
    prune_worktrees()
    if str(workdir_path) in listed_worktrees():
        if workdir_path.exists():
            warn("worktree kept: still registered after remove")
            emit(0)
        removed = run(["git", "worktree", "remove", str(workdir_path)], repo)
        prune_worktrees()
        if str(workdir_path) in listed_worktrees():
            detail = removed.stderr.strip() or "stale worktree metadata remains"
            warn("worktree kept: " + detail)
            emit(0)
    result["worktreeRemoved"] = True
    log("removed worktree " + str(workdir_path))

if not branch:
    result["branchDeleted"] = True
    result["remoteBranchDeleted"] = True
    emit(0)

keep_branches = False
if workdir_path == repo_path:
    result["branchDeleted"] = False
else:
    tip = run(["git", "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}"], repo)
    if tip.returncode:
        result["branchDeleted"] = True
    elif not sha_matches(tip.stdout, merged_full or merged_sha):
        warn(f"branch {branch} kept: it has commits that were not merged")
        keep_branches = True
    else:
        # -D because a squash or rebase merge leaves the branch "unmerged" to git.
        deleted = run(["git", "branch", "-D", branch], repo)
        result["branchDeleted"] = deleted.returncode == 0
        if deleted.returncode:
            warn("branch kept: " + deleted.stderr.strip())
            keep_branches = True
        else:
            log("deleted local branch " + branch)

has_origin = run(["git", "remote", "get-url", "origin"], repo).returncode == 0
if not has_origin:
    result["remoteBranchDeleted"] = True
    drop_remote_tracking(branch)
    emit(0)

if keep_branches:
    warn(f"remote branch {branch} kept: local work would be lost")
    emit(0)

tip, error = remote_tip(branch)
if error:
    warn(f"remote branch {branch} kept: {error}")
    emit(0)
if tip == "":
    result["remoteBranchDeleted"] = True
    drop_remote_tracking(branch)
    log("remote branch " + branch + " already gone")
    emit(0)
if not sha_matches(tip, merged_full or merged_sha):
    warn(f"remote branch {branch} kept: it has commits that were not merged")
    emit(0)

deleted = git_auth(["push", "origin", "--delete", branch], repo)
if deleted.returncode:
    # GitHub may already have deleted the head branch after merge.
    tip_after, error_after = remote_tip(branch)
    if tip_after == "":
        result["remoteBranchDeleted"] = True
        drop_remote_tracking(branch)
        log("remote branch " + branch + " already gone")
        emit(0)
    detail = deleted.stderr.strip() or error_after or "delete failed"
    warn(f"remote branch {branch} kept: {detail}")
    emit(0)

result["remoteBranchDeleted"] = True
drop_remote_tracking(branch)
log("deleted remote branch " + branch)
emit(0)
PY
