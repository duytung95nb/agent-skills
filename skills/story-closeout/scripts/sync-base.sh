#!/bin/bash
# Fetch the default branch after a status merge. Fast-forward the main checkout
# only when it is clean and already on that branch. Prints one JSON object.
#
# Usage: sync-base.sh --repo <path>
set -euo pipefail

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO=""

usage() {
  echo "usage: sync-base.sh --repo <path>" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "error: unknown argument $1" >&2; usage ;;
  esac
done

[ -n "$REPO" ] || usage

default_branch=""
ref="$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if [ -n "$ref" ]; then
  default_branch="${ref#refs/remotes/origin/}"
elif git -C "$REPO" rev-parse --verify --quiet origin/main >/dev/null; then
  default_branch=main
elif git -C "$REPO" rev-parse --verify --quiet origin/master >/dev/null; then
  default_branch=master
fi

fetched=false
if [ -n "$default_branch" ] && git -C "$REPO" remote get-url origin >/dev/null 2>&1; then
  if (cd "$REPO" && "$SCRIPT_DIR/git-with-token.sh" fetch origin "$default_branch") >/dev/null 2>&1; then
    fetched=true
  elif git -C "$REPO" fetch origin "$default_branch" >/dev/null 2>&1; then
    fetched=true
  fi
fi

pulled=false
reason=""
current="$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
dirty="$(git -C "$REPO" status --porcelain | grep -vE '(^|/)\.story-loop/' || true)"
if [ -z "$default_branch" ]; then
  reason="cannot resolve the default branch; pull it before the next story"
elif [ "$current" != "$default_branch" ]; then
  reason="main checkout is on $current; pull $default_branch before the next story"
elif [ -n "$dirty" ]; then
  reason="main checkout has uncommitted changes; pull $default_branch before the next story"
else
  if (cd "$REPO" && "$SCRIPT_DIR/git-with-token.sh" pull --ff-only) >/dev/null 2>&1 \
     || git -C "$REPO" pull --ff-only >/dev/null 2>&1; then
    pulled=true
  else
    reason="could not fast-forward $default_branch; pull it before the next story"
  fi
fi

if [ "$pulled" = true ]; then
  echo "[Sync] fast-forwarded $default_branch" >&2
elif [ -n "$reason" ]; then
  echo "[Sync] $reason" >&2
fi

python3 - "$default_branch" "$fetched" "$pulled" "$reason" <<'PY'
import json, sys
branch, fetched, pulled, reason = sys.argv[1:5]
json.dump({
    "defaultBranch": branch or None,
    "fetched": fetched == "true",
    "pulled": pulled == "true",
    "reason": reason or None,
}, sys.stdout, indent=2)
print()
PY
