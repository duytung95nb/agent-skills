#!/bin/bash
# Read-only context for opening a GitHub pull request from the current checkout.
# Status goes to stderr. One JSON object goes to stdout.
#
# Usage: gather-pr-context.sh
# Run from anywhere inside the repository the pull request is for.
set -u

die() { echo "error: $*" >&2; exit 1; }

command -v git >/dev/null 2>&1 || die "git is not installed"
command -v python3 >/dev/null 2>&1 || die "python3 is required to encode the report"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not inside a git repository"

export GIT_TERMINAL_PROMPT=0
export GH_PROMPT_DISABLED=1

case "$-" in
  *x*) die "refusing to run with shell tracing enabled" ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/github-token.sh" || true

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

put() { printf '%s' "$2" > "$TMP/$1"; }

ROOT="$(git rev-parse --show-toplevel)"
put root "$ROOT"

BRANCH="$(git branch --show-current 2>/dev/null || true)"
put branch "$BRANCH"
if [ -n "$BRANCH" ]; then put detached false; else put detached true; fi

SHA="$(git rev-parse HEAD 2>/dev/null || true)"
put head_sha "$SHA"

REMOTE_URL="$(git remote get-url origin 2>/dev/null || true)"
put remote_url "$REMOTE_URL"

UPSTREAM="$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
put upstream "$UPSTREAM"
AHEAD=""
BEHIND=""
if [ -n "$UPSTREAM" ]; then
  COUNTS="$(git rev-list --left-right --count '@{upstream}...HEAD' 2>/dev/null || true)"
  BEHIND="$(printf '%s' "$COUNTS" | awk '{print $1}')"
  AHEAD="$(printf '%s' "$COUNTS" | awk '{print $2}')"
fi
put ahead "$AHEAD"
put behind "$BEHIND"

# -uall lists files inside untracked directories so secret detection sees them.
git status --porcelain=v1 -uall > "$TMP/status.txt" 2>/dev/null || true

GH_OK=false
GH_ERROR=""
GH_LOGIN=""
# gh reads GH_TOKEN and ignores an invalid keyring login. Never call gh auth login here.
if ! command -v gh >/dev/null 2>&1; then
  GH_ERROR="gh is not installed"
elif [ -z "${GH_TOKEN:-}" ]; then
  GH_ERROR="GH_TOKEN is not set. Export GH_TOKEN or set it in .env. Do not run gh auth login."
elif LOGIN="$(gh api user --jq .login 2>"$TMP/gh-auth-err")"; then
  GH_OK=true
  GH_LOGIN="$LOGIN"
else
  GH_ERROR="$(python3 - "$TMP/gh-auth-err" << 'PY'
import os, pathlib, sys
err = pathlib.Path(sys.argv[1]).read_text(errors="replace")
token = os.environ.get("GH_TOKEN", "")
if token:
    err = err.replace(token, "[redacted]")
print(" ".join(err.split()))
PY
)"
  [ -n "$GH_ERROR" ] || GH_ERROR="GH_TOKEN was rejected by GitHub"
fi
put gh_ok "$GH_OK"
put gh_error "$GH_ERROR"
put gh_login "$GH_LOGIN"
put token_source "${GITHUB_TOKEN_SOURCE:-}"

DEFAULT=""
REPO=""
if [ "$GH_OK" = true ]; then
  if gh repo view --json nameWithOwner,defaultBranchRef > "$TMP/repo.json" 2>"$TMP/gh-repo-err"; then
    DEFAULT="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print((d.get("defaultBranchRef") or {}).get("name") or "")' "$TMP/repo.json")"
    REPO="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("nameWithOwner") or "")' "$TMP/repo.json")"
  else
    put gh_repo_error "$(tr '\n' ' ' < "$TMP/gh-repo-err" | sed 's/[[:space:]]*$//')"
  fi
fi
put repo "$REPO"

if [ -z "$DEFAULT" ]; then
  REF="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  DEFAULT="${REF#origin/}"
fi
if [ -z "$DEFAULT" ]; then
  if git rev-parse --verify --quiet origin/main >/dev/null; then DEFAULT=main
  elif git rev-parse --verify --quiet origin/master >/dev/null; then DEFAULT=master
  elif git rev-parse --verify --quiet main >/dev/null; then DEFAULT=main
  elif git rev-parse --verify --quiet master >/dev/null; then DEFAULT=master
  fi
fi
put default_branch "$DEFAULT"

BASE_REF=""
BASE_FROM=""
if [ -n "$DEFAULT" ]; then
  if git rev-parse --verify --quiet "origin/$DEFAULT" >/dev/null; then
    BASE_REF="origin/$DEFAULT"
    BASE_FROM="origin"
  elif git rev-parse --verify --quiet "$DEFAULT" >/dev/null; then
    BASE_REF="$DEFAULT"
    BASE_FROM="local"
  fi
fi
put base_ref "$BASE_REF"
put base_from "$BASE_FROM"

: > "$TMP/commits.txt"
: > "$TMP/name-status.txt"
: > "$TMP/diff-stat.txt"
if [ -n "$BASE_REF" ] && [ -n "$SHA" ]; then
  # two-dot log: commits on HEAD that are not in the base (the pull request commits).
  # three-dot diff: patch since the merge base, which is what GitHub reviews.
  git log --format='%h%x09%s' "$BASE_REF..HEAD" > "$TMP/commits.txt" 2>/dev/null || true
  git diff --name-status "$BASE_REF...HEAD" > "$TMP/name-status.txt" 2>/dev/null || true
  git diff --stat "$BASE_REF...HEAD" > "$TMP/diff-stat.txt" 2>/dev/null || true
fi

: > "$TMP/recent-titles.txt"
: > "$TMP/existing-pr.json"
if [ "$GH_OK" = true ]; then
  gh pr list --state merged --limit 8 --json title --jq '.[].title' > "$TMP/recent-titles.txt" 2>/dev/null || true
  if [ -n "$BRANCH" ]; then
    gh pr view --json url,number,state,title,isDraft > "$TMP/existing-pr.json" 2>/dev/null || true
  fi
fi

python3 - "$TMP" << 'PY'
import json, os, re, sys

d = sys.argv[1]

def read(name):
    path = os.path.join(d, name)
    if not os.path.exists(path):
        return ""
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()

def field(name):
    return read(name).strip()

allow = re.compile(r"^\.env\.(example|sample|template)$", re.I)
segment = re.compile(
    r"^(\.env($|\.)|.*credentials.*|.*secrets?.*|id_rsa|id_dsa|.*\.pem|.*\.p12|.*\.pfx|.*\.key)$",
    re.I,
)

def is_sensitive(path):
    path = path.strip().strip('"')
    if " -> " in path:
        path = path.split(" -> ", 1)[1].strip().strip('"')
    parts = [part for part in re.split(r"[/\\]", path) if part and part != ".."]
    return any(segment.match(part) and not allow.match(part) for part in parts)

commits = []
for line in read("commits.txt").splitlines():
    if not line.strip():
        continue
    sha, _, subject = line.partition("\t")
    commits.append({"sha": sha, "subject": subject})

files = []
for line in read("name-status.txt").splitlines():
    if not line.strip():
        continue
    parts = line.split("\t")
    files.append({"status": parts[0], "path": parts[-1]})

status_lines = [line for line in read("status.txt").splitlines() if line.strip()]

in_diff = []
for entry in files:
    if is_sensitive(entry["path"]) and entry["path"] not in in_diff:
        in_diff.append(entry["path"])
in_worktree = []
for line in status_lines:
    path = line[3:] if len(line) > 3 else line
    if is_sensitive(path) and path not in in_worktree:
        in_worktree.append(path)
flagged = list(in_diff)
for path in in_worktree:
    if path not in flagged:
        flagged.append(path)

existing = None
raw_pr = read("existing-pr.json").strip()
if raw_pr:
    try:
        existing = json.loads(raw_pr)
    except json.JSONDecodeError:
        existing = None

ahead = field("ahead")
behind = field("behind")
ahead_n = int(ahead) if ahead.isdigit() else None
behind_n = int(behind) if behind.isdigit() else None

branch = field("branch")
default_branch = field("default_branch")

report = {
    "root": field("root"),
    "branch": branch or None,
    "detached": field("detached") == "true",
    "on_default_branch": bool(branch) and branch == default_branch,
    "head_sha": field("head_sha") or None,
    "default_branch": default_branch or None,
    "base_ref": field("base_ref") or None,
    "base_from": field("base_from") or None,
    "remote_url": field("remote_url") or None,
    "repo": field("repo") or None,
    "upstream": field("upstream") or None,
    "ahead": ahead_n,
    "behind": behind_n,
    "diverged": bool(ahead_n and behind_n),
    "gh": {
        "ok": field("gh_ok") == "true",
        "method": "token" if field("token_source") or field("gh_ok") == "true" else None,
        "source": field("token_source") or None,
        "login": field("gh_login") or None,
        "error": field("gh_error") or None,
        "repo_error": field("gh_repo_error") or None,
    },
    "existing_pr": existing,
    "commits": commits,
    "files": files,
    "diff_stat": read("diff-stat.txt").rstrip(),
    "status": status_lines,
    "sensitive_paths": flagged,
    "sensitive_in_diff": in_diff,
    "recent_pr_titles": [line for line in read("recent-titles.txt").splitlines() if line.strip()],
}

json.dump(report, sys.stdout, indent=2)
sys.stdout.write("\n")
PY
