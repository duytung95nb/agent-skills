#!/bin/bash
# Refuse a pull request that is not a QE-passed, CI-passed story implementation
# authorized for closeout. Prints one JSON object on stdout. Never prints a token.
#
# Usage:
#   qualify-pr.sh --repo <path> --url <pr-url> --sha <verified-sha> --story-id <id>
#     --qe-passed true|false --ci-passed true|false --human-confirmed true|false
#     [--auto-closeout true|false] [--workdir <path>] [--branch <name>]
#     [--kind implementation|status]
# Closeout is authorized when --human-confirmed true or --auto-closeout true.
set -euo pipefail

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

REPO=""
URL=""
SHA=""
STORY_ID=""
QE_PASSED=""
CI_PASSED=""
HUMAN_CONFIRMED=""
AUTO_CLOSEOUT="false"
WORKDIR=""
BRANCH=""
KIND="implementation"

usage() {
  echo "usage: qualify-pr.sh --repo <path> --url <pr-url> --sha <sha> --story-id <id> --qe-passed true|false --ci-passed true|false --human-confirmed true|false [--auto-closeout true|false] [--workdir <path>] [--branch <name>] [--kind implementation|status]" >&2
  exit 2
}

die() { echo "error: $*" >&2; exit 2; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:-}"; shift 2 ;;
    --url) URL="${2:-}"; shift 2 ;;
    --sha) SHA="${2:-}"; shift 2 ;;
    --story-id) STORY_ID="${2:-}"; shift 2 ;;
    --qe-passed) QE_PASSED="${2:-}"; shift 2 ;;
    --ci-passed) CI_PASSED="${2:-}"; shift 2 ;;
    --human-confirmed) HUMAN_CONFIRMED="${2:-}"; shift 2 ;;
    --auto-closeout) AUTO_CLOSEOUT="${2:-}"; shift 2 ;;
    --workdir) WORKDIR="${2:-}"; shift 2 ;;
    --branch) BRANCH="${2:-}"; shift 2 ;;
    --kind) KIND="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) die "unknown argument $1" ;;
  esac
done

[ -n "$REPO" ] && [ -n "$URL" ] && [ -n "$SHA" ] && [ -n "$STORY_ID" ] || usage
[ -n "$QE_PASSED" ] && [ -n "$CI_PASSED" ] && [ -n "$HUMAN_CONFIRMED" ] || usage
case "$KIND" in
  implementation|status) ;;
  *) die "--kind must be implementation or status" ;;
esac
case "$AUTO_CLOSEOUT" in
  true|false) ;;
  *) die "--auto-closeout must be true or false" ;;
esac

emit() {
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import json, sys
ok, reason, url, sha, already = sys.argv[1:6]
json.dump({
    "ok": ok == "true",
    "reason": reason or None,
    "url": url,
    "sha": sha,
    "alreadyMerged": already == "true",
}, sys.stdout, indent=2)
print()
PY
}

refuse() {
  emit false "$1" "$URL" "$SHA" false
  echo "[Qualify] $1" >&2
  exit 1
}

if [ "$QE_PASSED" != "true" ]; then
  refuse "QE did not pass; a round-limit pull request is never merged"
fi
if [ "$KIND" = "implementation" ] && [ "$CI_PASSED" != "true" ]; then
  refuse "CI did not pass"
fi
if [ "$HUMAN_CONFIRMED" != "true" ] && [ "$AUTO_CLOSEOUT" != "true" ]; then
  refuse "a human has not confirmed the merge and automatic closeout was not requested"
fi

if [ -n "$WORKDIR" ] && [ -d "$WORKDIR" ]; then
  dirty="$(git -C "$WORKDIR" status --porcelain | grep -vE '(^|/)\.story-loop/' || true)"
  if [ -n "$dirty" ]; then
    refuse "the worktree has uncommitted changes"
  fi
  head="$(git -C "$WORKDIR" rev-parse HEAD)"
  if [ "$head" != "$SHA" ]; then
    refuse "the worktree head $head is not the verified commit $SHA"
  fi
fi

view="$(cd "$REPO" && "$SCRIPT_DIR/gh-with-token.sh" pr view "$URL" --json state,isDraft,headRefOid,headRefName,url)" \
  || refuse "cannot read the pull request"

result="$(python3 - "$view" "$SHA" "$STORY_ID" "$KIND" "$BRANCH" <<'PY'
import json, sys
raw, sha, story_id, kind, branch = sys.argv[1:6]
pr = json.loads(raw)
state = pr.get("state") or ""
head = pr.get("headRefOid") or ""
name = pr.get("headRefName") or ""
if state == "MERGED":
    if head and head != sha:
        print("the merged pull request head is not the verified commit")
        sys.exit(0)
    print("already-merged")
    sys.exit(0)
if state != "OPEN":
    print("the pull request is not open")
    sys.exit(0)
if pr.get("isDraft"):
    print("the pull request is a draft")
    sys.exit(0)
if head != sha:
    print("GitHub head is not the verified commit")
    sys.exit(0)
if kind == "implementation":
    expected = branch or ("story/%s" % story_id)
    if name and name != expected and name != ("story/%s" % story_id):
        print("the pull request is not the story implementation branch")
        sys.exit(0)
elif kind == "status":
    expected = branch or ("story-status/%s" % story_id)
    if name and name != expected:
        print("the pull request is not the story status branch")
        sys.exit(0)
print("ok")
PY
)"

if [ "$result" = "ok" ]; then
  emit true "" "$URL" "$SHA" false
  echo "[Qualify] $URL ok" >&2
  exit 0
fi
if [ "$result" = "already-merged" ]; then
  emit true "" "$URL" "$SHA" true
  echo "[Qualify] $URL already merged" >&2
  exit 0
fi
refuse "$result"
