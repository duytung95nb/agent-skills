#!/bin/bash
# SWE / QE / PR / CI driver. Deterministic work only: keys, preflight, worktree,
# prompts, static checks, report parse, merge, cleanup. Does not start agents.
#
# This session's parent agent reads the JSON on stdout and starts each agent
# with the Task tool (local, this chat). Then it re-runs this script with
# --agent-reply and --agent-id.
#
# Usage: run-story-loop.sh <story-file-or-id> [options]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/prompts.sh"

storyloop_refuse_xtrace

EXIT_PASS=0
EXIT_STARTUP=1
EXIT_FAILED=2
EXIT_GATE=3
EXIT_PREFLIGHT=4
EXIT_MERGE=5

HELP='Usage: run-story-loop.sh <story-file-or-id> [options]

Drives a software-engineer, quality-engineer, pull-request, and CI-check loop.
This script never starts agents. The parent Cursor chat starts each one
with the Task tool using the JSON on stdout, then re-runs this script
with --agent-reply <file> --agent-id <id>.

Options:
  --max-rounds <n>      QE rounds before giving up (default: config or 3)
  --model <id>          Model for SWE and QE (does not change the PR or CI agent)
  --swe-model <id>      Engineer model (default: grok-4.7-high)
  --qe-model <id>       Quality-engineer model (default: cursor-grok-4.6-high)
  --pr-model <id>       Pull-request agent model (default: gemini-3-flash)
  --ci-model <id>       CI-check agent model (default: cursor-grok-4.6-high)
  --qe-only             Skip implementation; verify the current work, fix on failure
  --resume              Continue an interrupted or stopped run from .story-loop state
  --in-place            Work in this checkout instead of a git worktree
  --allow-dirty         With --in-place, start from a dirty tree
  --base <sha>          Diff base for QE (default: HEAD when the run starts)
  --no-commit           Do not commit the result on the story branch (worktree mode)
  --no-pr               Skip opening a pull request after QE passes
  --no-merge            Stop after CI is green; do not merge or clean up
  --merge-method <m>    squash (default), merge, or rebase
  --merge-timeout <s>   Longest wait for CI and mergeability (default: 1800)
  --allow-no-checks     Merge a pull request that reports no CI checks
  --allow-paid-providers  Accepted for compatibility; Task subagents inherit this session
  --config <path>       Config file (default: <repo>/.story-loop.json)
  --agents <path>       Per-agent YAML (default: <repo>/.story-loop.agents.yaml)
  --dry-run             Resolve the story, run preflight, print the prompts, call nothing
  --quiet               Do not print prompt paths twice
  --agent-reply <file>  Full text of the last Task subagent
  --agent-id <id>       Task agent id of the last subagent
  --agent-hung <file>   Hang report from watch-agent.sh; rewrite the prompt and re-spin
  --watch-interval <s>  Seconds between hang checks (default: config or 60)
  --stall-timeout <s>   No-progress seconds before a hang stop (default: config or 180)
  --command-timeout <s> Longest a workdir command may run without progress (default: 600)
  --max-hang-retries <n> Hang recoveries per spin before the loop stops (default: 2)
  --no-watch            Start Task agents in the foreground and skip hang checks
  -h, --help

Exit codes: 0 next spin, QE passed, or round-limit PR opened (see qePassed),
1 startup/config error, 2 run failed or PR failed, 3 blocked on a gate,
4 preflight refused, 5 PR opened but not merged. After a PR is opened the loop
starts a CI agent that waits until every check finishes. CI failures go back to
SWE. After a QE PASS and green CI the loop merges the pull request and removes
the worktree. When QE still fails at --max-rounds, the loop opens a PR that
lists remaining defects instead of stopping, still checks CI, and never merges.
'

MAX_ROUNDS=""
MODEL=""
SWE_MODEL=""
QE_MODEL=""
PR_MODEL=""
CI_MODEL=""
QE_ONLY=0
RESUME=0
IN_PLACE=0
ALLOW_DIRTY=0
BASE_OVERRIDE=""
COMMIT=1
RAISE_PR=1
MERGE=1
MERGE_METHOD="squash"
MERGE_TIMEOUT=1800
ALLOW_NO_CHECKS=0
DRY_RUN=0
QUIET=0
CONFIG_PATH=""
AGENTS_PATH=""
AGENT_REPLY=""
AGENT_ID=""
AGENT_HUNG=""
WATCH_INTERVAL=""
STALL_TIMEOUT=""
COMMAND_TIMEOUT=""
MAX_HANG_RETRIES=""
NO_WATCH=0
STORY_ARG=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --max-rounds) MAX_ROUNDS="${2:-}"; shift 2 ;;
    --model) MODEL="${2:-}"; shift 2 ;;
    --swe-model) SWE_MODEL="${2:-}"; shift 2 ;;
    --qe-model) QE_MODEL="${2:-}"; shift 2 ;;
    --pr-model) PR_MODEL="${2:-}"; shift 2 ;;
    --ci-model) CI_MODEL="${2:-}"; shift 2 ;;
    --qe-only) QE_ONLY=1; shift ;;
    --resume) RESUME=1; shift ;;
    --in-place) IN_PLACE=1; shift ;;
    --allow-dirty) ALLOW_DIRTY=1; shift ;;
    --base) BASE_OVERRIDE="${2:-}"; shift 2 ;;
    --no-commit) COMMIT=0; shift ;;
    --no-pr) RAISE_PR=0; shift ;;
    --no-merge) MERGE=0; shift ;;
    --merge-method) MERGE_METHOD="${2:-}"; shift 2 ;;
    --merge-timeout) MERGE_TIMEOUT="${2:-}"; shift 2 ;;
    --allow-no-checks) ALLOW_NO_CHECKS=1; shift ;;
    --allow-paid-providers) shift ;;
    --config) CONFIG_PATH="${2:-}"; shift 2 ;;
    --agents) AGENTS_PATH="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --quiet) QUIET=1; shift ;;
    --agent-reply) AGENT_REPLY="${2:-}"; shift 2 ;;
    --agent-id) AGENT_ID="${2:-}"; shift 2 ;;
    --agent-hung) AGENT_HUNG="${2:-}"; shift 2 ;;
    --watch-interval) WATCH_INTERVAL="${2:-}"; shift 2 ;;
    --stall-timeout) STALL_TIMEOUT="${2:-}"; shift 2 ;;
    --command-timeout) COMMAND_TIMEOUT="${2:-}"; shift 2 ;;
    --max-hang-retries) MAX_HANG_RETRIES="${2:-}"; shift 2 ;;
    --no-watch) NO_WATCH=1; shift ;;
    -h|--help) printf '%s' "$HELP"; exit "$EXIT_PASS" ;;
    --) shift; break ;;
    -*) storyloop_die "unknown option $1" ;;
    *)
      if [ -z "$STORY_ARG" ]; then
        STORY_ARG="$1"
        shift
      else
        storyloop_die "unexpected argument $1"
      fi
      ;;
  esac
done

if [ -z "$STORY_ARG" ]; then
  printf '%s' "$HELP" >&2
  exit "$EXIT_STARTUP"
fi

if [ -n "$AGENT_REPLY" ] && [ ! -f "$AGENT_REPLY" ]; then
  storyloop_die "agent reply file does not exist"
fi
if [ -n "$AGENT_HUNG" ] && [ ! -f "$AGENT_HUNG" ]; then
  storyloop_die "hang report file does not exist"
fi
if [ -n "$AGENT_REPLY" ] && [ -n "$AGENT_HUNG" ]; then
  storyloop_die "pass either --agent-reply or --agent-hung, not both"
fi

case "$MERGE_METHOD" in
  squash|merge|rebase) ;;
  *) storyloop_die "--merge-method must be squash, merge, or rebase" ;;
esac
case "$MERGE_TIMEOUT" in
  ''|*[!0-9]*) storyloop_die "--merge-timeout must be a number of seconds" ;;
esac
for watch_num in "$WATCH_INTERVAL" "$STALL_TIMEOUT" "$COMMAND_TIMEOUT" "$MAX_HANG_RETRIES"; do
  if [ -n "$watch_num" ]; then
    case "$watch_num" in
      ''|*[!0-9]*) storyloop_die "watch timeouts and --max-hang-retries must be positive integers" ;;
    esac
    if [ "$watch_num" -lt 1 ]; then
      storyloop_die "watch timeouts and --max-hang-retries must be positive integers"
    fi
  fi
done

START_DIR="$(pwd)"
REPO_ROOT="$(git -C "$START_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
[ -n "$REPO_ROOT" ] || REPO_ROOT="$START_DIR"

if [ -z "$CONFIG_PATH" ]; then
  CONFIG_PATH="$REPO_ROOT/.story-loop.json"
fi

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

CONFIG_JSON="$TMP/config.json"
if [ -f "$CONFIG_PATH" ]; then
  storyloop_py load_config "$CONFIG_PATH" > "$CONFIG_JSON"
else
  if [ "$CONFIG_PATH" != "$REPO_ROOT/.story-loop.json" ]; then
    storyloop_die "cannot read config $CONFIG_PATH"
  fi
  storyloop_py load_config "$CONFIG_PATH" > "$CONFIG_JSON"
fi

if [ -z "$AGENTS_PATH" ]; then
  AGENTS_PATH="$REPO_ROOT/.story-loop.agents.yaml"
elif [ ! -f "$AGENTS_PATH" ]; then
  storyloop_die "cannot read agents file $AGENTS_PATH"
fi
python3 "$SCRIPT_DIR/agents.py" merge "$CONFIG_JSON" "$AGENTS_PATH" > "$TMP/merged.json"
mv "$TMP/merged.json" "$CONFIG_JSON"

STORY_JSON="$TMP/story.json"
storyloop_py resolve_story "$REPO_ROOT" "$STORY_ARG" "$CONFIG_JSON" > "$STORY_JSON"
STORY_ID="$(storyloop_json_get "$STORY_JSON" id)"
STORY_FILE="$(storyloop_json_get "$STORY_JSON" file)"
STORY_PATH="$(storyloop_json_get "$STORY_JSON" path)"

PRE_JSON="$TMP/preflight.json"
storyloop_py preflight "$REPO_ROOT" "$STORY_PATH" "$CONFIG_JSON" > "$PRE_JSON"
PROBLEM_COUNT="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["problems"]))' "$PRE_JSON")"
if [ "$PROBLEM_COUNT" != 0 ]; then
  storyloop_log "[Preflight] $STORY_ID refused:"
  python3 -c 'import json,sys; [print("  - "+p, file=sys.stderr) for p in json.load(open(sys.argv[1]))["problems"]]' "$PRE_JSON"
  if [ "$DRY_RUN" != 1 ]; then
    printf '{"action":"stop","code":%s,"message":"preflight refused"}\n' "$EXIT_PREFLIGHT"
    exit "$EXIT_PREFLIGHT"
  fi
else
  storyloop_log "[Preflight] $STORY_ID ok ($STORY_FILE)"
fi

if [ -z "$MAX_ROUNDS" ]; then
  MAX_ROUNDS="$(storyloop_json_get "$CONFIG_JSON" maxRounds)"
fi
case "$MAX_ROUNDS" in
  ''|*[!0-9]*) storyloop_die "--max-rounds must be a positive integer" ;;
esac
if [ "$MAX_ROUNDS" -lt 1 ]; then
  storyloop_die "--max-rounds must be a positive integer"
fi

[ -n "$WATCH_INTERVAL" ] || WATCH_INTERVAL="$(storyloop_json_get "$CONFIG_JSON" watchInterval)"
[ -n "$STALL_TIMEOUT" ] || STALL_TIMEOUT="$(storyloop_json_get "$CONFIG_JSON" stallTimeout)"
[ -n "$COMMAND_TIMEOUT" ] || COMMAND_TIMEOUT="$(storyloop_json_get "$CONFIG_JSON" commandTimeout)"
[ -n "$MAX_HANG_RETRIES" ] || MAX_HANG_RETRIES="$(storyloop_json_get "$CONFIG_JSON" maxHangRetries)"
WATCH_INTERVAL="${WATCH_INTERVAL:-60}"
STALL_TIMEOUT="${STALL_TIMEOUT:-180}"
COMMAND_TIMEOUT="${COMMAND_TIMEOUT:-600}"
MAX_HANG_RETRIES="${MAX_HANG_RETRIES:-2}"

SHARED_MODEL="${MODEL:-${STORY_LOOP_MODEL:-}}"
SWE_MODEL="${SWE_MODEL:-$SHARED_MODEL}"
QE_MODEL="${QE_MODEL:-$SHARED_MODEL}"
PR_MODEL="${PR_MODEL:-${STORY_LOOP_PR_MODEL:-}}"
[ -n "$SWE_MODEL" ] || SWE_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.swe.model)"
[ -n "$QE_MODEL" ] || QE_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.qe.model)"
[ -n "$PR_MODEL" ] || PR_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.pr.model)"
[ -n "$CI_MODEL" ] || CI_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.ci.model)"
SWE_MODEL="${SWE_MODEL:-grok-4.7-high}"
QE_MODEL="${QE_MODEL:-cursor-grok-4.6-high}"
PR_MODEL="${PR_MODEL:-gemini-3-flash}"
CI_MODEL="${CI_MODEL:-cursor-grok-4.6-high}"

check_keys_args=()
[ "$RAISE_PR" = 0 ] && check_keys_args+=(--no-pr)
check_keys_args+=(--repo "$REPO_ROOT")
KEYS_JSON="$TMP/keys.json"
set +e
bash "$SCRIPT_DIR/check-keys.sh" "${check_keys_args[@]}" > "$KEYS_JSON"
KEYS_CODE=$?
set -e
GH_OK="$(storyloop_json_get "$KEYS_JSON" githubToken.ok)"
GH_NAME="$(storyloop_json_get "$KEYS_JSON" githubToken.name)"
GH_SOURCE="$(storyloop_json_get "$KEYS_JSON" githubToken.source)"
if [ "$RAISE_PR" = 1 ]; then
  if [ "$GH_OK" = "true" ]; then
    storyloop_log "[Keys] ${GH_NAME:-GH_TOKEN} ok ($GH_SOURCE)"
  else
    storyloop_log "[Keys] GH_TOKEN missing"
  fi
fi
if [ "$DRY_RUN" != 1 ] && [ "$KEYS_CODE" != 0 ]; then
  printf '{"action":"stop","code":%s,"message":"GH_TOKEN is not set. Export it or add it to .env in the repository. Do not paste the key into the chat."}\n' "$EXIT_STARTUP"
  exit "$EXIT_STARTUP"
fi

PR_SKILL="$(storyloop_pr_skill_dir "$SCRIPT_DIR" || true)"

if [ "$DRY_RUN" = 1 ]; then
  echo "Models: SWE=$SWE_MODEL QE=$QE_MODEL PR=$PR_MODEL CI=$CI_MODEL"
  echo "Watch: interval=${WATCH_INTERVAL}s stall=${STALL_TIMEOUT}s command=${COMMAND_TIMEOUT}s hangRetries=$MAX_HANG_RETRIES watch=$([ "$NO_WATCH" = 1 ] && echo off || echo on)"
  echo "=== SWE implement prompt ==="
  storyloop_swe_implement_prompt "<workdir>" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON"
  echo
  echo "=== QE prompt (round 1) ==="
  echo '[]' > "$TMP/static.json"
  storyloop_qe_prompt "<workdir>" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" "<base-sha>" 1 "$TMP/static.json"
  echo
  echo "=== PR prompt (after QE PASS) ==="
  storyloop_pr_prompt "<workdir>" "$STORY_ID" "$STORY_FILE" "<base-sha>" "story/$STORY_ID" "$PR_SKILL" "" "$CONFIG_JSON"
  echo
  echo "=== CI prompt (after the pull request) ==="
  storyloop_ci_prompt "<workdir>" "$STORY_ID" "$STORY_FILE" "https://github.com/owner/repo/pull/N" "story/$STORY_ID" "$MERGE_TIMEOUT" "$CONFIG_JSON" 1 "$PR_SKILL"
  if [ "$PROBLEM_COUNT" != 0 ]; then
    exit "$EXIT_PREFLIGHT"
  fi
  exit "$EXIT_PASS"
fi

RUN_DIR="$REPO_ROOT/.story-loop/runs/$STORY_ID"
STATE_PATH="$RUN_DIR/state.json"
mkdir -p "$RUN_DIR"
storyloop_exclude_locally "$REPO_ROOT" ".story-loop/"
cp "$CONFIG_JSON" "$RUN_DIR/config.json"
CONFIG_JSON="$RUN_DIR/config.json"

WORKDIR=""
BRANCH=""
PHASE=""
ROUND=0
SWE_AGENT_ID=""
AWAITING=""
LAST_AGENT_ID=""
PR_URL=""
BASE_SHA=""
QE_TRACKED=""
CI_ROUND=0
CI_TRACKED=""
CI_FIX_ROUND=0
HANG_RETRIES=0

load_state_vars() {
  WORKDIR="$(storyloop_json_get "$STATE_PATH" workdir)"
  BRANCH="$(storyloop_json_get "$STATE_PATH" branch)"
  PHASE="$(storyloop_json_get "$STATE_PATH" phase)"
  ROUND="$(storyloop_json_get "$STATE_PATH" round)"
  SWE_AGENT_ID="$(storyloop_json_get "$STATE_PATH" sweAgentId)"
  AWAITING="$(storyloop_json_get "$STATE_PATH" awaiting)"
  LAST_AGENT_ID="$(storyloop_json_get "$STATE_PATH" lastAgentId)"
  PR_URL="$(storyloop_json_get "$STATE_PATH" prUrl)"
  BASE_SHA="$(storyloop_json_get "$STATE_PATH" baseSha)"
  QE_TRACKED="$(storyloop_json_get "$STATE_PATH" qeTracked)"
  CI_ROUND="$(storyloop_json_get "$STATE_PATH" ciRound)"
  CI_TRACKED="$(storyloop_json_get "$STATE_PATH" ciTracked)"
  CI_FIX_ROUND="$(storyloop_json_get "$STATE_PATH" ciFixRound)"
  HANG_RETRIES="$(storyloop_json_get "$STATE_PATH" hangRetries)"
  [ -n "$ROUND" ] || ROUND=0
  [ -n "$CI_ROUND" ] || CI_ROUND=0
  [ -n "$CI_FIX_ROUND" ] || CI_FIX_ROUND=0
  [ -n "$HANG_RETRIES" ] || HANG_RETRIES=0
}

save_patch() {
  local patch="$RUN_DIR/state-patch.json"
  printf '%s\n' "$1" > "$patch"
  storyloop_py merge_state_file "$STATE_PATH" "$patch" >/dev/null
  load_state_vars
}

emit_stop() {
  local code="$1" message="$2"
  storyloop_log "[runner] $message"
  python3 - "$code" "$message" <<'PY'
import json, sys
json.dump({"action": "stop", "code": int(sys.argv[1]), "message": sys.argv[2]}, sys.stdout, indent=2)
print()
PY
  exit "$code"
}

emit_done() {
  local qe_passed remaining
  qe_passed="$(storyloop_json_get "$STATE_PATH" qePassed)"
  [ -n "$qe_passed" ] || qe_passed="true"
  remaining="$RUN_DIR/pending-defects.json"
  if [ "$qe_passed" = "true" ]; then
    storyloop_log "[DONE] $STORY_ID passed QE in round $ROUND"
  else
    storyloop_log "[DONE] $STORY_ID did not pass QE after $ROUND round(s); published with remaining defects"
  fi
  [ -n "$PR_URL" ] && storyloop_log "  pull request: $PR_URL"
  local merged
  merged="$(storyloop_json_get "$STATE_PATH" merged)"
  if [ "$merged" = "true" ]; then
    storyloop_log "  merged; run git pull on the base branch before the next story"
  elif [ -n "$BRANCH" ]; then
    storyloop_log "  review: git diff ${BASE_SHA:0:7}..$BRANCH"
    storyloop_log "  cleanup: git worktree remove $WORKDIR"
  fi
  python3 - "$STORY_ID" "$ROUND" "$PR_URL" "$BRANCH" "$WORKDIR" "$BASE_SHA" "$qe_passed" "$remaining" "$merged" <<'PY'
import json, os, sys
story, round_, url, branch, workdir, base, qe_passed, defects_path, merged = sys.argv[1:10]
defects = []
if qe_passed != "true" and os.path.isfile(defects_path):
    defects = json.load(open(defects_path))
json.dump({
    "action": "done",
    "code": 0,
    "storyId": story,
    "round": int(round_),
    "qePassed": qe_passed == "true",
    "prUrl": url or None,
    "merged": merged == "true",
    "branch": branch or None,
    "workdir": workdir,
    "baseSha": base,
    "remainingDefects": defects,
}, sys.stdout, indent=2)
print()
PY
  exit "$EXIT_PASS"
}

emit_spin() {
  local label="$1" role="$2" model="$3" resume="${4:-}"
  python3 - "$label" "$role" "$model" "$resume" "$RUN_DIR/prompt.txt" "$WORKDIR" "$RUN_DIR" "$STATE_PATH" \
    "$NO_WATCH" "$WATCH_INTERVAL" "$STALL_TIMEOUT" "$COMMAND_TIMEOUT" "$MAX_HANG_RETRIES" \
    "$SCRIPT_DIR/watch-agent.sh" "$SCRIPT_DIR/stop-hung.sh" "$MERGE_TIMEOUT" "$HANG_RETRIES" <<'PY'
import json, sys
(label, role, model, resume, prompt, workdir, rundir, state,
 no_watch, watch_interval, stall_timeout, command_timeout, max_hang_retries,
 watch_script, stop_script, merge_timeout, hang_retries) = sys.argv[1:18]
watch = no_watch != "1"
json.dump({
    "action": "spin",
    "label": label,
    "role": role,
    "model": model,
    "promptFile": prompt,
    "workdir": workdir,
    "resume": resume or None,
    "subagentType": "generalPurpose",
    "environment": "local",
    "runInBackground": watch,
    "watch": watch,
    "watchInterval": int(watch_interval),
    "stallTimeout": int(stall_timeout),
    "commandTimeout": int(command_timeout),
    "maxHangRetries": int(max_hang_retries),
    "hangRetries": int(hang_retries or 0),
    "ciTimeout": int(merge_timeout),
    "watchScript": watch_script,
    "stopScript": stop_script,
    "runDir": rundir,
    "stateFile": state,
}, sys.stdout, indent=2)
print()
PY
  storyloop_log "[$label] model=$model"
  [ -n "$resume" ] && storyloop_log "[$label] resume=$resume"
  [ "$QUIET" = 1 ] || storyloop_log "[$label] prompt=$RUN_DIR/prompt.txt workdir=$WORKDIR"
  exit "$EXIT_PASS"
}

role_for_awaiting() {
  case "$1" in
    SWE:*) echo SWE ;;
    QE:*) echo QE ;;
    PR:*) echo PR ;;
    CI:*) echo CI ;;
    *) echo SWE ;;
  esac
}

model_for_role() {
  case "$1" in
    SWE) echo "$SWE_MODEL" ;;
    QE) echo "$QE_MODEL" ;;
    PR) echo "$PR_MODEL" ;;
    CI) echo "$CI_MODEL" ;;
    *) echo "$SWE_MODEL" ;;
  esac
}

resume_for_awaiting() {
  case "$1" in
    SWE:*) echo "$SWE_AGENT_ID" ;;
    QE:*:reformat|PR:reformat|CI:*:reformat) echo "$LAST_AGENT_ID" ;;
    *) echo "" ;;
  esac
}

recover_hung_agent() {
  local label="$AWAITING" role model resume next hang_copy
  [ -n "$label" ] || emit_stop "$EXIT_STARTUP" "got --agent-hung but nothing is awaiting"
  [ -n "$AGENT_ID" ] || emit_stop "$EXIT_STARTUP" "--agent-id is required with --agent-hung"
  next=$((HANG_RETRIES + 1))
  hang_copy="$RUN_DIR/hang-$next.json"
  cp "$AGENT_HUNG" "$hang_copy"
  if [ "$next" -gt "$MAX_HANG_RETRIES" ]; then
    save_patch "$(python3 - "$next" "$AGENT_ID" <<'PY'
import json, sys
print(json.dumps({"hangRetries": int(sys.argv[1]), "lastAgentId": sys.argv[2]}))
PY
)"
    emit_stop "$EXIT_FAILED" "agent $label stayed hung after $MAX_HANG_RETRIES recoveries. See $hang_copy. Inspect the workdir, then --resume."
  fi
  if [ ! -f "$RUN_DIR/original-prompt.txt" ]; then
    cp "$RUN_DIR/prompt.txt" "$RUN_DIR/original-prompt.txt"
  fi
  role="$(role_for_awaiting "$label")"
  storyloop_hang_recover_prompt "$WORKDIR" "$role" "$hang_copy" "$RUN_DIR/original-prompt.txt" > "$RUN_DIR/prompt.txt"
  save_patch "$(python3 - "$AGENT_ID" "$next" "$role" <<'PY'
import json, sys
agent, retries, role = sys.argv[1:4]
patch = {"lastAgentId": agent, "hangRetries": int(retries)}
if role == "SWE":
    patch["sweAgentId"] = agent
print(json.dumps(patch))
PY
)"
  storyloop_log "[Watch] $label hung; recovery $next/$MAX_HANG_RETRIES"
  resume="$AGENT_ID"
  model="$(model_for_role "$role")"
  emit_spin "$label" "$role" "$model" "$resume"
}

reset_hang_state() {
  rm -f "$RUN_DIR/original-prompt.txt" "$RUN_DIR/watch-state.json"
  save_patch '{"hangRetries":0}'
}

write_and_spin_swe() {
  local label="$1" kind="$2"
  reset_hang_state
  if [ "$kind" = "implement" ]; then
    storyloop_swe_implement_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" > "$RUN_DIR/prompt.txt"
  elif [ "$kind" = "continue" ]; then
    storyloop_swe_continue_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" > "$RUN_DIR/prompt.txt"
  elif [ "$kind" = "fix" ]; then
    storyloop_json_get "$STATE_PATH" pendingDefects > "$RUN_DIR/pending-defects.json"
    storyloop_swe_fix_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$ROUND" "$RUN_DIR/pending-defects.json" "$CONFIG_JSON" > "$RUN_DIR/prompt.txt"
  elif [ "$kind" = "ci-fix" ]; then
    storyloop_json_get "$STATE_PATH" pendingDefects > "$RUN_DIR/pending-defects.json"
    storyloop_swe_ci_fix_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CI_FIX_ROUND" "$RUN_DIR/pending-defects.json" "$CONFIG_JSON" "$PR_URL" > "$RUN_DIR/prompt.txt"
  else
    storyloop_swe_finalize_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" "$ROUND" > "$RUN_DIR/prompt.txt"
  fi
  save_patch "$(python3 - "$label" <<'PY'
import json, sys
print(json.dumps({"awaiting": sys.argv[1]}))
PY
)"
  emit_spin "$label" "SWE" "$SWE_MODEL" "$SWE_AGENT_ID"
}

write_and_spin_qe() {
  local round="$1" reformat="${2:-}"
  reset_hang_state
  if [ -n "$reformat" ]; then
    storyloop_qe_reformat_prompt "$WORKDIR" > "$RUN_DIR/prompt.txt"
    save_patch "$(python3 - "$round" <<'PY'
import json, sys
print(json.dumps({"awaiting": "QE:round-%s:reformat" % sys.argv[1]}))
PY
)"
    emit_spin "QE:round-$round:reformat" "QE" "$QE_MODEL" "$LAST_AGENT_ID"
  fi
  storyloop_py static_checks "$WORKDIR" "$BASE_SHA" "$CONFIG_JSON" > "$RUN_DIR/static-round-$round.json"
  local n
  n="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$RUN_DIR/static-round-$round.json")"
  storyloop_log "[Static] $n violation(s)"
  local tracked
  tracked="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
  save_patch "$(python3 - "$tracked" "$round" <<'PY'
import json, sys
print(json.dumps({"qeTracked": sys.argv[1], "awaiting": "QE:round-%s" % sys.argv[2]}))
PY
)"
  storyloop_qe_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" "$BASE_SHA" "$round" "$RUN_DIR/static-round-$round.json" > "$RUN_DIR/prompt.txt"
  emit_spin "QE:round-$round" "QE" "$QE_MODEL" ""
}

commit_story_work() {
  local message="$1"
  if [ -n "$BRANCH" ] && [ "$(storyloop_json_get "$STATE_PATH" commit)" = "true" ]; then
    if storyloop_commit_all "$WORKDIR" "$message"; then
      storyloop_log "[Git] committed on $BRANCH"
    else
      storyloop_log "[Git] nothing to commit"
    fi
  fi
}

enter_exhausted_publish() {
  storyloop_log "[runner] $STORY_ID still failing after $ROUND QE round(s); opening a PR that lists remaining defects"
  save_patch '{"qePassed": false, "awaiting": ""}'
  storyloop_json_get "$STATE_PATH" pendingDefects > "$RUN_DIR/pending-defects.json"
  commit_story_work "$STORY_ID: implementation after $ROUND QE rounds (remaining defects)"
  if [ "$(storyloop_json_get "$STATE_PATH" raisePr)" = "true" ]; then
    save_patch '{"phase":"raising-pr","awaiting":""}'
  else
    save_patch '{"phase":"done","awaiting":""}'
  fi
  load_state_vars
}

write_and_spin_pr() {
  local reformat="${1:-}" defects=""
  reset_hang_state
  if [ -n "$reformat" ]; then
    storyloop_pr_reformat_prompt "$WORKDIR" > "$RUN_DIR/prompt.txt"
    save_patch '{"awaiting":"PR:reformat"}'
    emit_spin "PR:reformat" "PR" "$PR_MODEL" "$LAST_AGENT_ID"
  fi
  if [ "$(storyloop_json_get "$STATE_PATH" qePassed)" = "false" ]; then
    storyloop_json_get "$STATE_PATH" pendingDefects > "$RUN_DIR/pending-defects.json"
    defects="$RUN_DIR/pending-defects.json"
  fi
  storyloop_pr_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$BASE_SHA" "$BRANCH" "$PR_SKILL" "$defects" "$CONFIG_JSON" > "$RUN_DIR/prompt.txt"
  save_patch '{"awaiting":"PR:raise"}'
  emit_spin "PR:raise" "PR" "$PR_MODEL" ""
}

write_and_spin_ci() {
  local round="$1" reformat="${2:-}"
  reset_hang_state
  if [ -n "$reformat" ]; then
    storyloop_ci_reformat_prompt "$WORKDIR" > "$RUN_DIR/prompt.txt"
    save_patch "$(python3 - "$round" <<'PY'
import json, sys
print(json.dumps({"awaiting": "CI:round-%s:reformat" % sys.argv[1]}))
PY
)"
    emit_spin "CI:round-$round:reformat" "CI" "$CI_MODEL" "$LAST_AGENT_ID"
  fi
  local tracked
  tracked="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
  save_patch "$(python3 - "$tracked" "$round" <<'PY'
import json, sys
print(json.dumps({"ciTracked": sys.argv[1], "ciRound": int(sys.argv[2]), "awaiting": "CI:round-%s" % sys.argv[2]}))
PY
)"
  storyloop_ci_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$PR_URL" "$BRANCH" "$MERGE_TIMEOUT" "$CONFIG_JSON" "$round" "$PR_SKILL" > "$RUN_DIR/prompt.txt"
  emit_spin "CI:round-$round" "CI" "$CI_MODEL" ""
}

merge_pull_request() {
  local head verified code=0
  head="$(storyloop_head_sha "$WORKDIR")"
  verified="$(storyloop_json_get "$STATE_PATH" verifiedSha)"
  if [ -n "$BRANCH" ] && ! storyloop_is_clean "$WORKDIR" '^\.story-loop/'; then
    emit_stop "$EXIT_MERGE" "not merged: $WORKDIR has uncommitted changes. Commit them or discard them, then --resume."
  fi
  if [ "$head" != "$verified" ]; then
    # Never merge commits QE has not seen.
    storyloop_log "[Merge] the branch changed after QE passed; verifying again"
    save_patch '{"phase":"verifying","awaiting":""}'
    advance
    return
  fi
  local args=(--repo "$REPO_ROOT" --workdir "$WORKDIR" --branch "$BRANCH" --url "$PR_URL" --sha "$head"
    --method "$MERGE_METHOD" --timeout "$MERGE_TIMEOUT")
  [ "$ALLOW_NO_CHECKS" = 1 ] && args+=(--allow-no-checks)
  python3 "$SCRIPT_DIR/merge.py" "${args[@]}" > "$RUN_DIR/merge.json" || code=$?
  if [ "$code" != 0 ]; then
    local merge_err
    merge_err="$(storyloop_json_get "$RUN_DIR/merge.json" error)"
    case "$merge_err" in
      "CI failed:"*|*"no CI checks reported"*)
        storyloop_log "[Merge] CI is not green; checking again"
        save_patch '{"phase":"checking-ci","awaiting":""}'
        advance
        return
        ;;
    esac
    emit_stop "$EXIT_MERGE" "not merged: ${merge_err}. Pull request: $PR_URL. Fix it, then --resume."
  fi
  save_patch '{"phase":"done","merged":true}'
  emit_done
}

init_state() {
  local workdir="$1" branch="${2:-}"
  local sha
  sha="${BASE_OVERRIDE:-$(storyloop_head_sha "$workdir")}"
  local phase="implementing"
  [ "$QE_ONLY" = 1 ] && phase="verifying"
  python3 - "$STATE_PATH" "$STORY_ID" "$sha" "$workdir" "$branch" "$phase" "$MAX_ROUNDS" "$SWE_MODEL" "$QE_MODEL" "$PR_MODEL" "$CI_MODEL" "$COMMIT" "$RAISE_PR" "$IN_PLACE" "$MERGE" <<'PY'
import json, sys
path, story, sha, workdir, branch, phase, rounds, swe, qe, pr, ci, commit, raise_pr, in_place, merge = sys.argv[1:16]
state = {
    "storyId": story,
    "baseSha": sha,
    "workdir": workdir,
    "phase": phase,
    "round": 0,
    "ciRound": 0,
    "ciFixRound": 0,
    "hangRetries": 0,
    "pendingDefects": [],
    "awaiting": "",
    "maxRounds": int(rounds),
    "sweModel": swe,
    "qeModel": qe,
    "prModel": pr,
    "ciModel": ci,
    "commit": commit == "1",
    "raisePr": raise_pr == "1",
    "inPlace": in_place == "1",
    "merge": merge == "1",
}
if branch:
    state["branch"] = branch
open(path, "w", encoding="utf-8").write(json.dumps(state, indent=2) + "\n")
PY
  load_state_vars
}

if [ -f "$STATE_PATH" ]; then
  load_state_vars
  NEVER_STARTED=0
  if [ "$PHASE" = "implementing" ] && [ "$ROUND" = "0" ] && [ -z "$SWE_AGENT_ID" ] && [ -z "$AWAITING" ]; then
    NEVER_STARTED=1
  fi
  if [ "$RESUME" != 1 ] && [ "$NEVER_STARTED" != 1 ] && [ -z "$AGENT_REPLY" ] && [ -z "$AGENT_HUNG" ]; then
    emit_stop "$EXIT_PREFLIGHT" "state already exists at $STATE_PATH. Use --resume to continue, or delete $RUN_DIR to start over."
  fi
  if [ ! -d "$WORKDIR" ] && [ "$PHASE" != "done" ] && [ "$PHASE" != "merging" ]; then
    emit_stop "$EXIT_PREFLIGHT" "working directory $WORKDIR from the earlier run is gone"
  fi
  if [ "$RESUME" = 1 ] && [ -n "$MAX_ROUNDS" ]; then
    save_patch "$(python3 - "$MAX_ROUNDS" <<'PY'
import json, sys
print(json.dumps({"maxRounds": int(sys.argv[1])}))
PY
)"
  fi
else
  if [ "$RESUME" = 1 ]; then
    emit_stop "$EXIT_PREFLIGHT" "--resume given but no state at $STATE_PATH"
  fi
  if [ "$IN_PLACE" != 1 ]; then
    if ! storyloop_is_clean "$REPO_ROOT" '^\.story-loop/'; then
      emit_stop "$EXIT_PREFLIGHT" "the working tree has uncommitted changes. Worktree mode starts from HEAD, so commit or stash first, or use --in-place."
    fi
    BRANCH="story/$STORY_ID"
    WORKDIR="$(cd "$(dirname "$REPO_ROOT")" && pwd)/$(basename "$REPO_ROOT").worktrees/$STORY_ID"
    storyloop_create_worktree "$REPO_ROOT" "$WORKDIR" "$BRANCH"
    if [ ! -f "$WORKDIR/$STORY_FILE" ]; then
      emit_stop "$EXIT_PREFLIGHT" "$STORY_FILE is not committed at HEAD, so the worktree cannot see it"
    fi
    init_state "$WORKDIR" "$BRANCH"
  else
    if [ "$QE_ONLY" != 1 ] && [ "$ALLOW_DIRTY" != 1 ]; then
      if ! storyloop_is_clean "$REPO_ROOT" '^\.story-loop/'; then
        emit_stop "$EXIT_PREFLIGHT" "the working tree has uncommitted changes. Commit them, pass --allow-dirty, or use --qe-only to verify existing work."
      fi
    fi
    init_state "$REPO_ROOT"
  fi
fi

if [ "$MERGE" = 0 ]; then
  save_patch '{"merge":false}'
fi

# Resume may raise the round cap stored in state.
if [ -n "$(storyloop_json_get "$STATE_PATH" maxRounds)" ]; then
  MAX_ROUNDS="$(storyloop_json_get "$STATE_PATH" maxRounds)"
fi
SWE_MODEL="$(storyloop_json_get "$STATE_PATH" sweModel)"
QE_MODEL="$(storyloop_json_get "$STATE_PATH" qeModel)"
PR_MODEL="$(storyloop_json_get "$STATE_PATH" prModel)"
[ -n "$SWE_MODEL" ] || SWE_MODEL="grok-4.7-high"
[ -n "$QE_MODEL" ] || QE_MODEL="cursor-grok-4.6-high"
[ -n "$PR_MODEL" ] || PR_MODEL="gemini-3-flash"
CI_MODEL="$(storyloop_json_get "$STATE_PATH" ciModel)"
[ -n "$CI_MODEL" ] || CI_MODEL="cursor-grok-4.6-high"

storyloop_log "[runner] $STORY_ID workdir=$WORKDIR base=${BASE_SHA:0:7} phase=$PHASE"

process_reply() {
  local label="$AWAITING"
  [ -n "$label" ] || emit_stop "$EXIT_STARTUP" "got --agent-reply but nothing is awaiting"
  [ -n "$AGENT_ID" ] || emit_stop "$EXIT_STARTUP" "--agent-id is required with --agent-reply"
  save_patch "$(python3 - "$AGENT_ID" <<'PY'
import json, sys
print(json.dumps({"lastAgentId": sys.argv[1]}))
PY
)"
  case "$label" in
    SWE:*)
      save_patch "$(python3 - "$AGENT_ID" <<'PY'
import json, sys
print(json.dumps({"sweAgentId": sys.argv[1], "lastAgentId": sys.argv[1], "awaiting": ""}))
PY
)"
      case "$label" in
        SWE:finalize)
          local cmd
          python3 -c 'import json,sys; [print(c) for c in json.load(open(sys.argv[1])).get("finalizeChecks") or []]' "$CONFIG_JSON" > "$TMP/finalize-cmds.txt"
          while IFS= read -r cmd || [ -n "$cmd" ]; do
            [ -z "$cmd" ] && continue
            storyloop_log "[Finalize] $cmd"
            if ! (cd "$WORKDIR" && bash -lc "$cmd"); then
              emit_stop "$EXIT_FAILED" "finalize check failed: $cmd"
            fi
          done < "$TMP/finalize-cmds.txt"
          commit_story_work "$STORY_ID: implemented and verified (QE round $ROUND)"
          if [ "$(storyloop_json_get "$STATE_PATH" raisePr)" = "true" ]; then
            save_patch '{"phase":"raising-pr","awaiting":"","qePassed": true}'
          else
            save_patch '{"phase":"done","awaiting":"","qePassed": true}'
          fi
          ;;
        SWE:ci-fix-*)
          commit_story_work "$STORY_ID: fix CI after check round $CI_ROUND"
          save_patch '{"phase":"raising-pr","awaiting":"","afterCiFix": true}'
          ;;
        *)
          save_patch '{"phase":"verifying","awaiting":""}'
          ;;
      esac
      ;;
    QE:round-*:reformat|QE:round-*)
      local round raw parsed
      round="${label#QE:round-}"
      round="${round%:reformat}"
      raw="$RUN_DIR/qe-round-$round.raw.txt"
      cp "$AGENT_REPLY" "$raw"
      set +e
      storyloop_py parse_qe "$raw" > "$TMP/qe-parsed.json"
      local parse_code=$?
      set -e
      if [ "$parse_code" != 0 ]; then
        case "$label" in
          *:reformat)
            emit_stop "$EXIT_FAILED" "QE gave no valid report: see $raw"
            ;;
          *)
            storyloop_log "[QE:round-$round] report unreadable; asking once more"
            LAST_AGENT_ID="$AGENT_ID"
            write_and_spin_qe "$round" reformat
            ;;
        esac
      fi
      python3 -c 'import json,sys; json.dump(json.load(open(sys.argv[1]))["report"], open(sys.argv[2],"w"), indent=2)' "$TMP/qe-parsed.json" "$RUN_DIR/qe-round-$round.json"
      local after
      after="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
      if [ -n "$QE_TRACKED" ] && [ "$after" != "$QE_TRACKED" ]; then
        emit_stop "$EXIT_FAILED" "QE round $round changed tracked files. Its verdict cannot be trusted. Inspect with git diff, undo, and re-run with --resume."
      fi
      local verdict criteria blocking static_file
      static_file="$RUN_DIR/static-round-$round.json"
      [ -f "$static_file" ] || { echo '[]' > "$static_file"; }
      verdict="$(storyloop_json_get "$RUN_DIR/qe-round-$round.json" verdict)"
      criteria="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["criteria"]))' "$RUN_DIR/qe-round-$round.json")"
      python3 - "$RUN_DIR/qe-round-$round.json" "$static_file" "$RUN_DIR/pending-defects.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
static = json.load(open(sys.argv[2]))
pending = list(static) + list(report.get("defects") or [])
json.dump(pending, open(sys.argv[3], "w"), indent=2)
for u in report.get("criteria") or []:
    if u.get("status") == "unverifiable":
        print("  unverifiable: %s (%s)" % (u.get("criterion"), u.get("evidence")), file=sys.stderr)
PY
      blocking="$(python3 -c 'import json,sys; print(sum(1 for d in json.load(open(sys.argv[1])) if d.get("severity")!="minor"))' "$RUN_DIR/pending-defects.json")"
      storyloop_log "[QE:round-$round] verdict=$verdict criteria=$criteria blocking=$blocking"
      if [ "$verdict" = "BLOCKED_ON_GATE" ]; then
        local gate
        gate="$(storyloop_json_get "$RUN_DIR/qe-round-$round.json" gateId)"
        save_patch "$(python3 - "$round" <<'PY'
import json, sys
print(json.dumps({"round": int(sys.argv[1]), "awaiting": ""}))
PY
)"
        emit_stop "$EXIT_GATE" "blocked on ${gate:-an open decision}. Record the answer, then run again with --resume."
      fi
      local effective static_n
      effective="$(storyloop_json_get "$TMP/qe-parsed.json" effectivePass)"
      static_n="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$RUN_DIR/static-round-$round.json" 2>/dev/null || echo 0)"
      [ -f "$RUN_DIR/static-round-$round.json" ] || static_n=0
      if [ "$effective" = "true" ] && [ "$static_n" = "0" ]; then
        python3 - "$STATE_PATH" "$round" <<'PY'
import json, sys
st = json.load(open(sys.argv[1]))
st["round"] = int(sys.argv[2])
st["phase"] = "finalizing"
st["pendingDefects"] = []
st["awaiting"] = ""
st["qePassed"] = True
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(st, indent=2) + "\n")
PY
        load_state_vars
      else
        python3 - "$STATE_PATH" "$round" "$RUN_DIR/pending-defects.json" <<'PY'
import json, sys
st = json.load(open(sys.argv[1]))
st["round"] = int(sys.argv[2])
st["phase"] = "fixing"
st["pendingDefects"] = json.load(open(sys.argv[3]))
st["awaiting"] = ""
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(st, indent=2) + "\n")
PY
        load_state_vars
        python3 -c 'import json,sys
d=json.load(open(sys.argv[1]))
for x in d:
    if x.get("severity")=="minor":
        continue
    loc=(x.get("file") or "") + ((":"+str(x["line"])) if x.get("line") else "")
    print("  %s [%s] %s %s" % (x.get("id"), x.get("severity"), loc, x.get("observed","")), file=sys.stderr)
' "$RUN_DIR/pending-defects.json"
        if [ "$ROUND" -ge "$MAX_ROUNDS" ]; then
          enter_exhausted_publish
        fi
      fi
      ;;
    PR:raise|PR:reformat)
      local raw="$RUN_DIR/pr.raw.txt"
      cp "$AGENT_REPLY" "$raw"
      set +e
      storyloop_py parse_pr "$raw" > "$RUN_DIR/pr.json"
      local parse_code=$?
      set -e
      if [ "$parse_code" != 0 ]; then
        case "$label" in
          PR:reformat)
            emit_stop "$EXIT_FAILED" "PR agent gave no valid report: see $raw"
            ;;
          *)
            storyloop_log "[PR] report unreadable; asking once more"
            LAST_AGENT_ID="$AGENT_ID"
            write_and_spin_pr reformat
            ;;
        esac
      fi
      local status url
      status="$(storyloop_json_get "$RUN_DIR/pr.json" status)"
      url="$(storyloop_json_get "$RUN_DIR/pr.json" url)"
      storyloop_log "[PR] status=$status${url:+ url=$url}"
      if [ "$status" = "failed" ]; then
        local err
        err="$(storyloop_json_get "$RUN_DIR/pr.json" error)"
        emit_stop "$EXIT_FAILED" "opening the pull request failed: ${err:-see pr.json}"
      fi
      local next="checking-ci" verified=""
      if [ "$(storyloop_json_get "$STATE_PATH" afterCiFix)" = "true" ] &&
         [ "$(storyloop_json_get "$STATE_PATH" qePassed)" = "true" ]; then
        next="verifying"
      fi
      if [ "$(storyloop_json_get "$STATE_PATH" qePassed)" = "true" ]; then
        verified="$(storyloop_head_sha "$WORKDIR")"
      fi
      save_patch "$(python3 - "$url" "$next" "$verified" <<'PY'
import json, sys
print(json.dumps({"prUrl": sys.argv[1], "phase": sys.argv[2], "verifiedSha": sys.argv[3], "awaiting": "", "afterCiFix": False}))
PY
)"
      ;;
    CI:round-*:reformat|CI:round-*)
      local round raw
      round="${label#CI:round-}"
      round="${round%:reformat}"
      raw="$RUN_DIR/ci-round-$round.raw.txt"
      cp "$AGENT_REPLY" "$raw"
      set +e
      storyloop_py parse_ci "$raw" > "$TMP/ci-parsed.json"
      local parse_code=$?
      set -e
      if [ "$parse_code" != 0 ]; then
        case "$label" in
          *:reformat)
            emit_stop "$EXIT_FAILED" "CI agent gave no valid report: see $raw"
            ;;
          *)
            storyloop_log "[CI:round-$round] report unreadable; asking once more"
            LAST_AGENT_ID="$AGENT_ID"
            write_and_spin_ci "$round" reformat
            ;;
        esac
      fi
      python3 -c 'import json,sys; json.dump(json.load(open(sys.argv[1]))["report"], open(sys.argv[2],"w"), indent=2)' "$TMP/ci-parsed.json" "$RUN_DIR/ci-round-$round.json"
      local after
      after="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
      if [ -n "$CI_TRACKED" ] && [ "$after" != "$CI_TRACKED" ]; then
        emit_stop "$EXIT_FAILED" "CI round $round changed tracked files. Its verdict cannot be trusted. Inspect with git diff, undo, and re-run with --resume."
      fi
      local verdict
      verdict="$(storyloop_json_get "$RUN_DIR/ci-round-$round.json" verdict)"
      storyloop_log "[CI:round-$round] verdict=$verdict"
      if [ "$verdict" = "PASS" ]; then
        local next="done"
        if [ "$(storyloop_json_get "$STATE_PATH" merge)" = "true" ] &&
           [ "$(storyloop_json_get "$STATE_PATH" qePassed)" = "true" ]; then
          next="merging"
        fi
        save_patch "$(python3 - "$round" "$next" <<'PY'
import json, sys
print(json.dumps({"ciRound": int(sys.argv[1]), "phase": sys.argv[2], "awaiting": "", "ciPassed": True, "pendingDefects": []}))
PY
)"
      else
        python3 - "$TMP/ci-parsed.json" "$RUN_DIR/pending-defects.json" <<'PY'
import json, sys
parsed = json.load(open(sys.argv[1]))
json.dump(parsed.get("defects") or [], open(sys.argv[2], "w"), indent=2)
for d in parsed.get("defects") or []:
    print("  %s [blocker] %s" % (d.get("id"), d.get("observed", "")), file=sys.stderr)
PY
        local next_fix
        next_fix=$((CI_FIX_ROUND + 1))
        if [ "$next_fix" -gt "$MAX_ROUNDS" ]; then
          save_patch "$(python3 - "$round" "$RUN_DIR/pending-defects.json" <<'PY'
import json, sys
print(json.dumps({"ciRound": int(sys.argv[1]), "phase": "checking-ci", "awaiting": "", "ciPassed": False, "pendingDefects": json.load(open(sys.argv[2]))}))
PY
)"
          emit_stop "$EXIT_MERGE" "CI still failing after $MAX_ROUNDS fix round(s). Pull request: $PR_URL. Fix it, then --resume."
        fi
        save_patch "$(python3 - "$round" "$next_fix" "$RUN_DIR/pending-defects.json" <<'PY'
import json, sys
print(json.dumps({"ciRound": int(sys.argv[1]), "ciFixRound": int(sys.argv[2]), "phase": "fixing-ci", "awaiting": "", "ciPassed": False, "pendingDefects": json.load(open(sys.argv[3]))}))
PY
)"
      fi
      ;;
    *)
      emit_stop "$EXIT_STARTUP" "unknown awaiting label $label"
      ;;
  esac
}

if [ -n "$AGENT_HUNG" ]; then
  recover_hung_agent
fi

if [ -n "$AGENT_REPLY" ]; then
  process_reply
fi

# Re-emit a spin that was already prepared (interrupt / --resume).
if [ -n "$AWAITING" ] && [ -z "$AGENT_REPLY" ] && [ -z "$AGENT_HUNG" ]; then
  if [ ! -f "$RUN_DIR/prompt.txt" ]; then
    emit_stop "$EXIT_FAILED" "awaiting $AWAITING but prompt.txt is missing; delete $RUN_DIR and start over"
  fi
  case "$AWAITING" in
    SWE:*) emit_spin "$AWAITING" "SWE" "$SWE_MODEL" "$SWE_AGENT_ID" ;;
    QE:*:reformat) emit_spin "$AWAITING" "QE" "$QE_MODEL" "$LAST_AGENT_ID" ;;
    QE:*) emit_spin "$AWAITING" "QE" "$QE_MODEL" "" ;;
    PR:reformat) emit_spin "$AWAITING" "PR" "$PR_MODEL" "$LAST_AGENT_ID" ;;
    PR:*) emit_spin "$AWAITING" "PR" "$PR_MODEL" "" ;;
    CI:*:reformat) emit_spin "$AWAITING" "CI" "$CI_MODEL" "$LAST_AGENT_ID" ;;
    CI:*) emit_spin "$AWAITING" "CI" "$CI_MODEL" "" ;;
    *) emit_stop "$EXIT_STARTUP" "unknown awaiting label $AWAITING" ;;
  esac
fi

advance() {
  load_state_vars
  case "$PHASE" in
    implementing)
      if [ -n "$SWE_AGENT_ID" ]; then
        write_and_spin_swe "SWE:implement" continue
      else
        write_and_spin_swe "SWE:implement" implement
      fi
      ;;
    fixing)
      if [ "$ROUND" -ge "$MAX_ROUNDS" ]; then
        enter_exhausted_publish
        advance
        return
      fi
      write_and_spin_swe "SWE:fix-$ROUND" fix
      ;;
    verifying)
      write_and_spin_qe "$((ROUND + 1))"
      ;;
    finalizing)
      write_and_spin_swe "SWE:finalize" finalize
      ;;
    raising-pr)
      if [ "$(storyloop_json_get "$STATE_PATH" raisePr)" != "true" ]; then
        save_patch '{"phase":"done"}'
        load_state_vars
        emit_done
      fi
      write_and_spin_pr
      ;;
    checking-ci)
      if [ -z "$PR_URL" ]; then
        emit_stop "$EXIT_FAILED" "checking CI but no pull request URL is stored"
      fi
      write_and_spin_ci "$((CI_ROUND + 1))"
      ;;
    fixing-ci)
      write_and_spin_swe "SWE:ci-fix-$CI_FIX_ROUND" ci-fix
      ;;
    merging)
      if [ "$(storyloop_json_get "$STATE_PATH" merge)" != "true" ]; then
        save_patch '{"phase":"done"}'
        emit_done
      fi
      # A worktree already removed by hand still needs its merge confirmed.
      if [ ! -d "$WORKDIR" ]; then
        emit_stop "$EXIT_MERGE" "not confirmed: $WORKDIR is gone. Check $PR_URL."
      fi
      merge_pull_request
      ;;
    done)
      emit_done
      ;;
    *)
      emit_stop "$EXIT_STARTUP" "unknown phase $PHASE"
      ;;
  esac
}

advance
