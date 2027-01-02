#!/bin/bash
# Create an isolated status worktree from the default branch after the
# implementation pull request is merged. Prints one JSON object on stdout.
#
# Usage: prepare-status-worktree.sh --repo <path> --story-id <id>
set -euo pipefail

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

REPO=""
STORY_ID=""

usage() {
  echo "usage: prepare-status-worktree.sh --repo <path> --story-id <id>" >&2
  exit 2
}

die() { echo "error: $*" >&2; exit 1; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --story-id) STORY_ID="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) die "unknown argument $1" ;;
  esac
done

[ -n "$REPO" ] && [ -n "$STORY_ID" ] || usage
[ -d "$REPO" ] || die "repo does not exist: $REPO"

default_branch=""
ref="$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if [ -n "$ref" ]; then
  default_branch="${ref#refs/remotes/origin/}"
elif git -C "$REPO" rev-parse --verify --quiet origin/main >/dev/null; then
  default_branch=main
elif git -C "$REPO" rev-parse --verify --quiet origin/master >/dev/null; then
  default_branch=master
else
  default_branch="$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
fi
[ -n "$default_branch" ] && [ "$default_branch" != "HEAD" ] || die "cannot resolve the default branch"

if git -C "$REPO" remote get-url origin >/dev/null 2>&1; then
  (cd "$REPO" && "$SCRIPT_DIR/git-with-token.sh" fetch origin "$default_branch") >/dev/null \
    || git -C "$REPO" fetch origin "$default_branch" >/dev/null \
    || true
fi

start_ref=""
if git -C "$REPO" rev-parse --verify --quiet "origin/$default_branch" >/dev/null; then
  start_ref="origin/$default_branch"
elif git -C "$REPO" rev-parse --verify --quiet "$default_branch" >/dev/null; then
  start_ref="$default_branch"
else
  die "cannot find $default_branch to create the status worktree"
fi

branch="story-status/$STORY_ID"
workdir="$(cd "$(dirname "$REPO")" && pwd)/$(basename "$REPO").worktrees/status-$STORY_ID"

if [ "$branch" = "story/$STORY_ID" ] || [ "$branch" = "crew/lessons-$STORY_ID" ]; then
  die "status branch must not be the story or lesson branch"
fi

mkdir -p "$(dirname "$workdir")"
if [ -e "$workdir" ]; then
  current="$(git -C "$workdir" rev-parse --abbrev-ref HEAD)"
  [ "$current" = "$branch" ] || die "status worktree exists on $current, expected $branch"
else
  if git -C "$REPO" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
    git -C "$REPO" worktree add "$workdir" "$branch" >&2
  else
    git -C "$REPO" worktree add -b "$branch" "$workdir" "$start_ref" >&2
  fi
fi

current="$(git -C "$workdir" rev-parse --abbrev-ref HEAD)"
[ "$current" != "$default_branch" ] || die "status worktree is on the default branch"
[ "$current" != "story/$STORY_ID" ] || die "status worktree is on the story branch"
[ "$current" != "crew/lessons-$STORY_ID" ] || die "status worktree is on the lesson branch"

base_sha="$(git -C "$workdir" rev-parse HEAD)"
echo "[Status] worktree $workdir on $branch from $start_ref" >&2

python3 - "$workdir" "$branch" "$default_branch" "$base_sha" "$start_ref" <<'PY'
import json, sys
workdir, branch, base, sha, start = sys.argv[1:6]
json.dump({
    "workdir": workdir,
    "branch": branch,
    "base": base,
    "baseSha": sha,
    "startRef": start,
}, sys.stdout, indent=2)
print()
PY
