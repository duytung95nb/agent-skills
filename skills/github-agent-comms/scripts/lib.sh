#!/bin/bash
# Shared helpers for github-agent-comms. Source this file; do not execute it.
# Bash 3.2 compatible. Python 3 is used only to read/write JSON.

comms_die() { echo "error: $*" >&2; exit 1; }

comms_log() { echo "$*" >&2; }

comms_refuse_xtrace() {
  case "$-" in
    *x*) comms_die "refusing to run with shell tracing enabled" ;;
  esac
}

comms_need_python() {
  command -v python3 >/dev/null 2>&1 || comms_die "python3 is required to parse JSON"
}

comms_need_gh() {
  command -v gh >/dev/null 2>&1 || comms_die "gh is not installed"
}

comms_need_git() {
  command -v git >/dev/null 2>&1 || comms_die "git is not installed"
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || comms_die "not inside a git repository"
}

comms_repo_root() {
  git rev-parse --show-toplevel
}

# GitHub owner/name from the origin remote. gh repo view on a fork prefers the parent.
comms_origin_name_with_owner() {
  local url
  url="$(git remote get-url origin 2>/dev/null)" || comms_die "origin remote is missing"
  python3 - "$url" <<'PY'
import re, sys
url = sys.argv[1].strip()
if url.endswith(".git"):
    url = url[:-4]
patterns = [
    r"^git@[^:]+:([^/]+)/([^/]+)$",
    r"^ssh://(?:git@)?[^/]+/([^/]+)/([^/]+)$",
    r"^https?://[^/]+/([^/]+)/([^/]+)$",
]
for pat in patterns:
    match = re.match(pat, url)
    if match:
        print("%s/%s" % (match.group(1), match.group(2)))
        sys.exit(0)
sys.stderr.write("error: cannot parse origin remote as owner/name\n")
sys.exit(1)
PY
}

comms_state_dir() {
  printf '%s\n' "$(comms_repo_root)/.agent-comms"
}

comms_ask_path() {
  printf '%s\n' "$(comms_state_dir)/last-ask.json"
}

comms_exclude_locally() {
  local root exclude
  root="$(comms_repo_root)"
  exclude="$(git -C "$root" rev-parse --git-path info/exclude)"
  mkdir -p "$(dirname "$exclude")"
  if [ -f "$exclude" ] && grep -qx '.agent-comms/' "$exclude"; then
    return 0
  fi
  printf '\n.agent-comms/\n' >> "$exclude"
}

comms_load_token() {
  local script_dir="$1"
  # shellcheck disable=SC1091
  source "$script_dir/github-token.sh" || comms_die "GitHub App placeholders are not filled, and GH_TOKEN is not set. Fill the skill .env and private key, or export GH_TOKEN. Do not paste secrets into the chat."
}

comms_gh() {
  local script_dir="$1"
  shift
  bash "$script_dir/gh-with-token.sh" "$@"
}

comms_redact() {
  python3 -c '
import os, sys
text = sys.stdin.read()
token = os.environ.get("GH_TOKEN", "")
if token:
    text = text.replace(token, "[redacted]")
sys.stdout.write(text)
'
}

comms_looks_secret() {
  python3 - "$1" <<'PY'
import os, re, sys
text = sys.argv[1]
token = os.environ.get("GH_TOKEN", "")
if token and token in text:
    sys.exit(0)
if re.search(r"\b(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{20,}\b", text):
    sys.exit(0)
if re.search(r"\bgithub_pat_[A-Za-z0-9_]{20,}\b", text):
    sys.exit(0)
if "BEGIN" in text and "PRIVATE KEY" in text:
    sys.exit(0)
sys.exit(1)
PY
}
