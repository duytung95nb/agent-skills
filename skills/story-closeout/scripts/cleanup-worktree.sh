#!/bin/bash
# Remove a story or status worktree and its local branch. Never forces away local work.
# Prints one JSON object on stdout.
#
# Usage: cleanup-worktree.sh --repo <path> --workdir <path> [--branch <name>] [--merged-sha <sha>]
set -euo pipefail

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 2 ;;
esac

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

python3 - "$REPO" "$WORKDIR" "$BRANCH" "$MERGED_SHA" <<'PY'
import json, subprocess, sys
from pathlib import Path

repo, workdir, branch, merged_sha = sys.argv[1:5]
result = {"worktreeRemoved": False, "branchDeleted": False, "warnings": []}

def run(args, cwd):
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True)

def log(message):
    print(f"[Cleanup] {message}", file=sys.stderr, flush=True)

if Path(workdir).resolve() == Path(repo).resolve():
    result["warnings"].append("in-place checkout kept")
    json.dump(result, sys.stdout, indent=2)
    print()
    sys.exit(0)

if Path(workdir).is_dir():
    removed = run(["git", "worktree", "remove", workdir], repo)
    if removed.returncode:
        result["warnings"].append("worktree kept: " + removed.stderr.strip())
        log(result["warnings"][-1])
        json.dump(result, sys.stdout, indent=2)
        print()
        sys.exit(0)
result["worktreeRemoved"] = True
log("removed worktree " + workdir)

if not branch:
    json.dump(result, sys.stdout, indent=2)
    print()
    sys.exit(0)

tip = run(["git", "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}"], repo)
if tip.returncode:
    result["branchDeleted"] = True
elif merged_sha and tip.stdout.strip() != merged_sha:
    result["warnings"].append(f"branch {branch} kept: it has commits that were not merged")
    log(result["warnings"][-1])
else:
    # -D because a squash or rebase merge leaves the branch "unmerged" to git.
    deleted = run(["git", "branch", "-D", branch], repo)
    result["branchDeleted"] = not deleted.returncode
    if deleted.returncode:
        result["warnings"].append("branch kept: " + deleted.stderr.strip())
        log(result["warnings"][-1])
    else:
        log("deleted local branch " + branch)

json.dump(result, sys.stdout, indent=2)
print()
PY
