#!/bin/bash
# Post a blocking question to a GitHub pull request or issue.
# Status goes to stderr. One JSON object goes to stdout. Never prints GH_TOKEN.
#
# Usage:
#   ask-human.sh --reason <text> --question <text> [options]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib.sh"

comms_refuse_xtrace
comms_need_python
comms_need_gh
comms_need_git

REASON=""
QUESTION=""
DEFAULT_CONTINUE=""
PR_NUMBER=""
ISSUE_NUMBER=""
MENTION=""
DRY_RUN=0
CREATE_ISSUE=1
FROM_AUTHORS=()
OPTION_KEYS=()
OPTION_LABELS=()

usage() {
  cat <<'EOF' >&2
Usage: ask-human.sh --reason <text> --question <text> [options]

  --reason <text>         Why work is blocked
  --question <text>       What the human must decide
  --option <key=label>    Repeatable choice, for example A=Stub the client
  --default <text>        What "continue" will do
  --pr <n>                Comment on this pull request
  --issue <n>             Comment on this issue
  --mention <login>       GitHub login to @mention (default: token user)
  --from <login>          Extra login allowed to reply. Repeatable
  --no-create-issue       Fail if there is no PR or issue to comment on
  --dry-run               Print the comment; do not post
EOF
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --reason) REASON="${2:-}"; shift 2 ;;
    --question) QUESTION="${2:-}"; shift 2 ;;
    --default) DEFAULT_CONTINUE="${2:-}"; shift 2 ;;
    --pr) PR_NUMBER="${2:-}"; shift 2 ;;
    --issue) ISSUE_NUMBER="${2:-}"; shift 2 ;;
    --mention) MENTION="${2:-}"; shift 2 ;;
    --from)
      [ -n "${2:-}" ] || usage
      FROM_AUTHORS+=("$2")
      shift 2
      ;;
    --option)
      raw="${2:-}"
      [ -n "$raw" ] || usage
      case "$raw" in
        *=*)
          OPTION_KEYS+=("${raw%%=*}")
          OPTION_LABELS+=("${raw#*=}")
          ;;
        *) comms_die "--option must look like key=label" ;;
      esac
      shift 2
      ;;
    --no-create-issue) CREATE_ISSUE=0; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage ;;
    *) comms_die "unknown option $1" ;;
  esac
done

[ -n "$REASON" ] || comms_die "--reason is required"
[ -n "$QUESTION" ] || comms_die "--question is required"
if [ -n "$PR_NUMBER" ] && [ -n "$ISSUE_NUMBER" ]; then
  comms_die "pass either --pr or --issue, not both"
fi
if [ -n "$PR_NUMBER" ]; then
  case "$PR_NUMBER" in ''|*[!0-9]*) comms_die "--pr must be a number" ;; esac
fi
if [ -n "$ISSUE_NUMBER" ]; then
  case "$ISSUE_NUMBER" in ''|*[!0-9]*) comms_die "--issue must be a number" ;; esac
fi

comms_load_token "$SCRIPT_DIR"
export GH_PROMPT_DISABLED=1
export GIT_TERMINAL_PROMPT=0

if comms_looks_secret "$REASON" || comms_looks_secret "$QUESTION" || comms_looks_secret "$DEFAULT_CONTINUE"; then
  comms_die "refusing to post text that looks like a secret"
fi

ROOT="$(comms_repo_root)"
STATE_DIR="$(comms_state_dir)"
ASK_PATH="$(comms_ask_path)"
mkdir -p "$STATE_DIR"
comms_exclude_locally

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

gh_err() {
  comms_gh "$SCRIPT_DIR" "$@" 2>"$TMP/gh-err"
}

if [ "${COMMS_AUTH_MODE:-}" = "app" ]; then
  AGENT_LOGIN="${COMMS_APP_LOGIN:-}"
  [ -n "$AGENT_LOGIN" ] || comms_die "GitHub App login could not be resolved"
else
  AGENT_LOGIN="$(gh_err api user --jq .login)" || {
    comms_redact < "$TMP/gh-err" >&2
    comms_die "GitHub rejected GH_TOKEN or gh cannot read the current user"
  }
fi

ORIGIN_REPO="$(comms_origin_name_with_owner)" || comms_die "cannot read the GitHub repository from origin"
REPO="$(gh_err repo view "$ORIGIN_REPO" --json nameWithOwner --jq .nameWithOwner)" || {
  comms_redact < "$TMP/gh-err" >&2
  comms_die "gh cannot see this repository"
}
export GH_REPO="$REPO"

if [ -z "$MENTION" ]; then
  if [ "${COMMS_AUTH_MODE:-}" = "app" ]; then
    MENTION="$(python3 "$SCRIPT_DIR/comms_config.py" get GITHUB_NOTIFY_LOGIN)" || true
    [ -n "$MENTION" ] || comms_die "GITHUB_NOTIFY_LOGIN is not set. Fill the skill .env placeholder with your GitHub login."
  else
    MENTION="$AGENT_LOGIN"
  fi
fi

KIND=""
NUMBER=""
HTML_URL=""

if [ -n "$PR_NUMBER" ]; then
  KIND="pr"
  NUMBER="$PR_NUMBER"
  HTML_URL="$(gh_err pr view "$NUMBER" -R "$REPO" --json url --jq .url)" || {
    comms_redact < "$TMP/gh-err" >&2
    comms_die "cannot read pull request $NUMBER"
  }
elif [ -n "$ISSUE_NUMBER" ]; then
  KIND="issue"
  NUMBER="$ISSUE_NUMBER"
  HTML_URL="$(gh_err issue view "$NUMBER" -R "$REPO" --json url --jq .url)" || {
    comms_redact < "$TMP/gh-err" >&2
    comms_die "cannot read issue $NUMBER"
  }
else
  if HTML_URL="$(gh_err pr view -R "$REPO" --json url,number,state --jq 'select(.state=="OPEN") | .url')" && [ -n "$HTML_URL" ]; then
    KIND="pr"
    NUMBER="$(comms_gh "$SCRIPT_DIR" pr view -R "$REPO" --json number --jq .number)"
  else
    ISSUES_ENABLED="$(gh_err repo view "$REPO" --json hasIssuesEnabled --jq .hasIssuesEnabled)" || {
      comms_redact < "$TMP/gh-err" >&2
      comms_die "cannot read whether issues are enabled"
    }
    if [ "$ISSUES_ENABLED" != "true" ]; then
      comms_die "this repository has issues disabled and the current branch has no open pull request. Pass --pr <n>, or open a pull request first."
    fi
    EXISTING="$(gh_err issue list -R "$REPO" --state open --limit 50 --json number,title,url \
      --jq '.[] | select(.title | startswith("[agent-inbox]")) | "\(.number)\t\(.url)"' | head -n 1 || true)"
    if [ -n "$EXISTING" ]; then
      KIND="issue"
      NUMBER="${EXISTING%%	*}"
      HTML_URL="${EXISTING#*	}"
    elif [ "$CREATE_ISSUE" = 1 ]; then
      KIND="issue"
      if [ "$DRY_RUN" = 1 ]; then
        NUMBER="0"
        HTML_URL="https://github.com/$REPO/issues/0"
      else
        comms_log "[comms] no open PR; creating an agent inbox issue"
        CREATE_JSON="$(gh_err issue create -R "$REPO" --title "[agent-inbox] Waiting on you" --body "$(cat <<'EOF'
This issue is the mobile inbox for Cursor agent questions.

Reply on this thread with `continue`, `drop`, `wait`, or a free-text answer.
Do not paste tokens or secrets.
EOF
)")" || {
          comms_redact < "$TMP/gh-err" >&2
          comms_die "failed to create the agent inbox issue"
        }
        HTML_URL="$(printf '%s\n' "$CREATE_JSON" | awk '{print $NF}')"
        NUMBER="$(printf '%s\n' "$HTML_URL" | awk -F/ '{print $NF}')"
      fi
    else
      comms_die "no open pull request or [agent-inbox] issue. Pass --pr, --issue, or allow issue creation."
    fi
  fi
fi

ASK_ID="ask-$(date -u +%Y%m%dT%H%M%SZ)-$$"

python3 - "$TMP/options.json" "${OPTION_KEYS[@]+"${OPTION_KEYS[@]}"}" -- "${OPTION_LABELS[@]+"${OPTION_LABELS[@]}"}" <<'PY'
import json, sys
args = sys.argv[1:]
path = args[0]
rest = args[1:]
if "--" in rest:
    idx = rest.index("--")
    keys, labels = rest[:idx], rest[idx + 1 :]
else:
    keys, labels = rest, []
options = [{"key": k, "label": l} for k, l in zip(keys, labels)]
json.dump(options, open(path, "w"), indent=2)
PY

python3 - "$TMP/body.md" "$ASK_ID" "$REASON" "$QUESTION" "$DEFAULT_CONTINUE" "$MENTION" "$TMP/options.json" <<'PY'
import json, sys
path, ask_id, reason, question, default, mention, options_path = sys.argv[1:8]
options = json.load(open(options_path, encoding="utf-8"))
lines = [
    f"@{mention} **Agent blocked**: needs your decision",
    "",
    f"**Why:** {reason}",
    f"**Question:** {question}",
    "",
]
if options:
    lines.append("**Options:**")
    for item in options:
        lines.append(f"- `{item['key']}` — {item['label']}")
    lines.append("")
if default:
    lines.append(f"**If you reply `continue`:** {default}")
    lines.append("")
lines.extend([
    "Reply on this thread from GitHub mobile with one of:",
    "- `continue` — keep working",
    "- `drop` — stop this work",
    "- `wait` — pause; the agent will keep watching",
    "- or type your answer",
    "",
    f"Ask id: `{ask_id}`",
    f"<!-- agent-comms-ask:{ask_id} -->",
    "",
])
open(path, "w", encoding="utf-8").write("\n".join(lines))
PY

if [ "$DRY_RUN" = 1 ]; then
  comms_log "[comms] dry-run; comment not posted"
  python3 - "$ASK_ID" "$REPO" "$KIND" "$NUMBER" "$HTML_URL" "$MENTION" "$AGENT_LOGIN" \
    "$REASON" "$QUESTION" "$DEFAULT_CONTINUE" "$TMP/options.json" "$TMP/body.md" \
    "$ASK_PATH" "${FROM_AUTHORS[@]+"${FROM_AUTHORS[@]}"}" <<'PY'
import json, sys
(ask_id, repo, kind, number, url, mention, agent, reason, question, default,
 options_path, body_path, ask_path) = sys.argv[1:14]
extra = sys.argv[14:]
authors = []
notify = mention
for login in [mention, notify, *extra]:
    if login and login not in authors:
        authors.append(login)
if agent and agent not in authors and not str(agent).endswith("[bot]"):
    authors.append(agent)
payload = {
    "ok": True,
    "dryRun": True,
    "askId": ask_id,
    "repo": repo,
    "kind": kind,
    "number": int(number),
    "url": url,
    "commentId": None,
    "commentUrl": None,
    "mention": mention,
    "agentLogin": agent,
    "allowedAuthors": authors,
    "reason": reason,
    "question": question,
    "defaultContinue": default,
    "options": json.load(open(options_path, encoding="utf-8")),
    "body": open(body_path, encoding="utf-8").read(),
    "askFile": ask_path,
}
json.dump(payload, sys.stdout, indent=2)
print()
PY
  exit 0
fi

comms_log "[comms] posting ask $ASK_ID on $KIND $NUMBER"
COMMENT_JSON="$(gh_err api "repos/$REPO/issues/$NUMBER/comments" --input - <<EOF
$(python3 - "$TMP/body.md" <<'PY'
import json, sys
print(json.dumps({"body": open(sys.argv[1], encoding="utf-8").read()}))
PY
)
EOF
)" || {
  comms_redact < "$TMP/gh-err" >&2
  comms_die "failed to post the GitHub comment"
}

python3 - "$ASK_PATH" "$ASK_ID" "$REPO" "$KIND" "$NUMBER" "$HTML_URL" "$MENTION" "$AGENT_LOGIN" \
  "$REASON" "$QUESTION" "$DEFAULT_CONTINUE" "$TMP/options.json" "$COMMENT_JSON" \
  "${FROM_AUTHORS[@]+"${FROM_AUTHORS[@]}"}" <<'PY'
import json, sys
(ask_path, ask_id, repo, kind, number, url, mention, agent, reason, question,
 default, options_path, comment_json) = sys.argv[1:14]
extra = sys.argv[14:]
comment = json.loads(comment_json)
authors = []
for login in [mention, *extra]:
    if login and login not in authors:
        authors.append(login)
if agent and agent not in authors and not str(agent).endswith("[bot]"):
    authors.append(agent)
payload = {
    "ok": True,
    "dryRun": False,
    "askId": ask_id,
    "repo": repo,
    "kind": kind,
    "number": int(number),
    "url": url,
    "commentId": comment.get("id"),
    "commentUrl": comment.get("html_url"),
    "createdAt": comment.get("created_at"),
    "mention": mention,
    "agentLogin": agent,
    "allowedAuthors": authors,
    "reason": reason,
    "question": question,
    "defaultContinue": default,
    "options": json.load(open(options_path, encoding="utf-8")),
    "askFile": ask_path,
}
open(ask_path, "w", encoding="utf-8").write(json.dumps(payload, indent=2) + "\n")
json.dump(payload, sys.stdout, indent=2)
print()
PY

comms_log "[comms] posted $HTML_URL"
