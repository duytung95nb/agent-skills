#!/bin/bash
# Watch a GitHub pull request or issue for a human reply to the last ask.
# Status goes to stderr. One JSON object goes to stdout. A sentinel line is
# printed after the JSON so a Cursor watch loop can wake on AGENT_COMMS_*.
#
# Usage:
#   watch-reply.sh [--ask-file <path>] [--interval <s>] [--timeout <s>] [--once]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib.sh"

comms_refuse_xtrace
comms_need_python
comms_need_gh
comms_need_git

ASK_FILE=""
INTERVAL=120
TIMEOUT=7200
ONCE=0

usage() {
  cat <<'EOF' >&2
Usage: watch-reply.sh [options]

  --ask-file <path>   Ask JSON from ask-human.sh (default: <repo>/.agent-comms/last-ask.json)
  --interval <s>      Seconds between polls (default: 120)
  --timeout <s>       Longest wait (default: 7200). 0 means no timeout
  --once              Poll once and exit
EOF
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --ask-file) ASK_FILE="${2:-}"; shift 2 ;;
    --interval) INTERVAL="${2:-}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-}"; shift 2 ;;
    --once) ONCE=1; shift ;;
    -h|--help) usage ;;
    *) comms_die "unknown option $1" ;;
  esac
done

case "$INTERVAL" in ''|*[!0-9]*) comms_die "--interval must be a number of seconds" ;; esac
case "$TIMEOUT" in ''|*[!0-9]*) comms_die "--timeout must be a number of seconds" ;; esac
if [ "$INTERVAL" -lt 5 ]; then
  comms_die "--interval must be at least 5 seconds"
fi

comms_load_token "$SCRIPT_DIR"
export GH_PROMPT_DISABLED=1
export GIT_TERMINAL_PROMPT=0

if [ -z "$ASK_FILE" ]; then
  ASK_FILE="$(comms_ask_path)"
fi
[ -f "$ASK_FILE" ] || comms_die "no ask file at $ASK_FILE. Run ask-human.sh first."

REPO="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["repo"])' "$ASK_FILE")"
NUMBER="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["number"])' "$ASK_FILE")"
ASK_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["askId"])' "$ASK_FILE")"
DRY="$(python3 -c 'import json,sys; print("1" if json.load(open(sys.argv[1])).get("dryRun") else "0")' "$ASK_FILE")"
if [ "$DRY" = 1 ]; then
  comms_die "last ask was a dry-run. Post a real ask before watching."
fi

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

STARTED="$(date +%s)"

emit() {
  local payload="$1" sentinel="$2" compact
  printf '%s\n' "$payload"
  compact="$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1]), separators=(",", ":")))' "$payload")"
  printf '%s %s\n' "$sentinel" "$compact"
}

poll_once() {
  if ! bash "$SCRIPT_DIR/gh-with-token.sh" api --paginate "repos/$REPO/issues/$NUMBER/comments" > "$TMP/comments.json" 2>"$TMP/gh-err"; then
    comms_redact < "$TMP/gh-err" >&2
    return 1
  fi
  python3 - "$TMP/comments.json" <<'PY'
import json, sys
raw = open(sys.argv[1], encoding="utf-8").read().strip()
if not raw:
    data = []
elif raw.startswith("["):
    data = json.loads(raw)
else:
    # gh --paginate may concatenate arrays. Flatten them.
    decoder = json.JSONDecoder()
    data = []
    idx = 0
    while idx < len(raw):
        while idx < len(raw) and raw[idx].isspace():
            idx += 1
        if idx >= len(raw):
            break
        obj, end = decoder.raw_decode(raw, idx)
        if isinstance(obj, list):
            data.extend(obj)
        else:
            data.append(obj)
        idx = end
json.dump(data, open(sys.argv[1], "w"), indent=2)
PY
  python3 "$SCRIPT_DIR/parse-reply.py" --ask "$ASK_FILE" --comments "$TMP/comments.json" > "$TMP/parsed.json"
}

comms_log "[comms] watching $REPO#$NUMBER for ask $ASK_ID every ${INTERVAL}s"

while true; do
  if poll_once; then
    FOUND="$(python3 -c 'import json,sys; print("1" if json.load(open(sys.argv[1])).get("found") else "0")' "$TMP/parsed.json")"
    if [ "$FOUND" = 1 ]; then
      PAYLOAD="$(python3 - "$ASK_FILE" "$TMP/parsed.json" <<'PY'
import json, sys
ask = json.load(open(sys.argv[1], encoding="utf-8"))
parsed = json.load(open(sys.argv[2], encoding="utf-8"))
out = {
    "ok": True,
    "found": True,
    "askId": ask.get("askId"),
    "repo": ask.get("repo"),
    "kind": ask.get("kind"),
    "number": ask.get("number"),
    "url": ask.get("url"),
    "decision": parsed.get("decision"),
    "answer": parsed.get("answer"),
    "author": parsed.get("author"),
    "commentId": parsed.get("commentId"),
    "commentUrl": parsed.get("commentUrl"),
}
print(json.dumps(out, indent=2))
PY
)"
      comms_log "[comms] reply decision=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["decision"])' "$TMP/parsed.json")"
      emit "$PAYLOAD" "AGENT_COMMS_REPLY"
      exit 0
    fi
  else
    comms_log "[comms] poll failed; retrying"
  fi

  NOW="$(date +%s)"
  ELAPSED=$((NOW - STARTED))
  if [ "$ONCE" = 1 ]; then
    PAYLOAD="$(python3 - "$ASK_FILE" "$ELAPSED" <<'PY'
import json, sys
ask = json.load(open(sys.argv[1], encoding="utf-8"))
print(json.dumps({
    "ok": True,
    "found": False,
    "decision": "pending",
    "askId": ask.get("askId"),
    "url": ask.get("url"),
    "elapsedSeconds": int(sys.argv[2]),
}, indent=2))
PY
)"
    emit "$PAYLOAD" "AGENT_COMMS_PENDING"
    exit 2
  fi
  if [ "$TIMEOUT" -gt 0 ] && [ "$ELAPSED" -ge "$TIMEOUT" ]; then
    PAYLOAD="$(python3 - "$ASK_FILE" "$ELAPSED" <<'PY'
import json, sys
ask = json.load(open(sys.argv[1], encoding="utf-8"))
print(json.dumps({
    "ok": True,
    "found": False,
    "decision": "timeout",
    "askId": ask.get("askId"),
    "url": ask.get("url"),
    "elapsedSeconds": int(sys.argv[2]),
}, indent=2))
PY
)"
    comms_log "[comms] timed out after ${ELAPSED}s with no reply"
    emit "$PAYLOAD" "AGENT_COMMS_TIMEOUT"
    exit 3
  fi
  comms_log "[comms] no reply yet (${ELAPSED}s); sleeping ${INTERVAL}s"
  sleep "$INTERVAL"
done
