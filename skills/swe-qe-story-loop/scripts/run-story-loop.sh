#!/bin/bash
# SWE / QE / PR / CI / CLOSEOUT / LEARN driver. Deterministic work only: keys, preflight,
# worktree, prompts, static checks, report parse, human-confirm gate, lesson PR.
# Does not start agents. Merge and worktree cleanup belong to story-closeout.
#
# This session's parent agent reads the JSON on stdout and starts each agent
# with the Task tool (local, this chat). Then it re-runs this script with
# --agent-reply and --agent-id.
#
# Usage: run-story-loop.sh <story-file-or-id> [options]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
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

Drives a software-engineer, quality-engineer, pull-request, CI-check, closeout, and lesson loop.
This script never starts agents. The parent Cursor chat starts each one
with the Task tool using the JSON on stdout, then re-runs this script
with --agent-reply <file> --agent-id <id>.

Options:
  --max-rounds <n>      QE rounds before giving up (default: config or 3)
  --model <id>          Model for SWE and QE (does not change the PR, CI, or LEARN agent)
  --swe-model <id>      Engineer model (default: crew/roster.yaml)
  --qe-model <id>       Quality-engineer model (default: crew/roster.yaml)
  --pr-model <id>       Pull-request agent model (default: crew/roster.yaml)
  --ci-model <id>       CI-check agent model (default: crew/roster.yaml)
  --learn-model <id>    Lesson agent model (default: crew/roster.yaml)
  --closeout-model <id> Closeout agent model (default: crew/roster.yaml)
  --confirm-merge       Human confirmed the implementation pull request merge
  --auto-closeout       After QE PASS and CI PASS, start closeout without waiting
  --learn               Run the lesson agent even when the default would skip it
  --no-learn            Skip the lesson agent and the lesson pull request
  --qe-only             Skip implementation; verify the current work, fix on failure
  --resume              Continue an interrupted or stopped run from .story-loop state
  --in-place            Work in this checkout instead of a git worktree
  --allow-dirty         With --in-place, start from a dirty tree
  --base <sha>          Diff base for QE (default: HEAD when the run starts)
  --no-commit           Do not commit the result on the story branch (worktree mode)
  --no-pr               Skip opening a pull request after QE passes
  --no-merge            Stop after CI is green; do not wait for closeout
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
SWE. After a QE PASS and green CI the loop stops and asks a human to confirm
the merge, unless --auto-closeout was given. After --resume --confirm-merge,
or immediately with --auto-closeout, it starts a CLOSEOUT agent that
follows story-closeout: merge the implementation PR, clean up the story
worktree, update story status on a separate PR, merge that PR, and clean up
the status worktree. When QE still fails at --max-rounds, the loop opens a PR
that lists remaining defects instead of stopping, still checks CI, and never
merges. After a successful closeout, or after a round-limit publish, a LEARN
agent may propose lessons and open a separate pull request into the default
branch. The lesson pull request is never merged by this loop.
'

MAX_ROUNDS=""
MODEL=""
SWE_MODEL=""
QE_MODEL=""
PR_MODEL=""
CI_MODEL=""
LEARN_MODEL=""
CLOSEOUT_MODEL=""
LEARN_FLAG=0
CONFIRM_MERGE=0
AUTO_CLOSEOUT=0
NO_LEARN=0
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
    --learn-model) LEARN_MODEL="${2:-}"; shift 2 ;;
    --closeout-model) CLOSEOUT_MODEL="${2:-}"; shift 2 ;;
    --confirm-merge) CONFIRM_MERGE=1; shift ;;
    --auto-closeout) AUTO_CLOSEOUT=1; shift ;;
    --learn) LEARN_FLAG=1; shift ;;
    --no-learn) NO_LEARN=1; shift ;;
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
if [ "$LEARN_FLAG" = 1 ] && [ "$NO_LEARN" = 1 ]; then
  storyloop_die "pass either --learn or --no-learn, not both"
fi
if [ "$AUTO_CLOSEOUT" = 1 ] && [ "$MERGE" = 0 ]; then
  storyloop_die "pass either --auto-closeout or --no-merge, not both"
fi
if [ "$AUTO_CLOSEOUT" = 1 ] && [ "$RAISE_PR" = 0 ]; then
  storyloop_die "--auto-closeout needs a pull request; do not combine it with --no-pr"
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
ASSET_ROOT="$(storyloop_main_checkout "$START_DIR")"
[ -n "$ASSET_ROOT" ] || ASSET_ROOT="$REPO_ROOT"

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
python3 "$SCRIPT_DIR/crew.py" attach "$TMP/merged.json" "$SKILL_DIR" "$ASSET_ROOT" > "$TMP/crew.json"
mv "$TMP/crew.json" "$CONFIG_JSON"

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
crew_field() {
  python3 "$SCRIPT_DIR/crew.py" field "$CONFIG_JSON" "$1" "$2"
}

[ -n "$SWE_MODEL" ] || SWE_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.swe.model)"
[ -n "$QE_MODEL" ] || QE_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.qe.model)"
[ -n "$PR_MODEL" ] || PR_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.pr.model)"
[ -n "$CI_MODEL" ] || CI_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.ci.model)"
[ -n "$LEARN_MODEL" ] || LEARN_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.learn.model)"
[ -n "$CLOSEOUT_MODEL" ] || CLOSEOUT_MODEL="$(storyloop_json_get "$CONFIG_JSON" agents.closeout.model)"
[ -n "$SWE_MODEL" ] || SWE_MODEL="$(crew_field swe model)"
[ -n "$QE_MODEL" ] || QE_MODEL="$(crew_field qe model)"
[ -n "$PR_MODEL" ] || PR_MODEL="$(crew_field pr model)"
[ -n "$CI_MODEL" ] || CI_MODEL="$(crew_field ci model)"
[ -n "$LEARN_MODEL" ] || LEARN_MODEL="$(crew_field learn model)"
[ -n "$CLOSEOUT_MODEL" ] || CLOSEOUT_MODEL="$(crew_field closeout model)"

check_keys_args=()
if [ "$RAISE_PR" = 0 ] && { [ "$LEARN_FLAG" != 1 ] || [ "$NO_LEARN" = 1 ]; }; then
  check_keys_args+=(--no-pr)
fi
check_keys_args+=(--repo "$REPO_ROOT")
KEYS_JSON="$TMP/keys.json"
set +e
bash "$SCRIPT_DIR/check-keys.sh" "${check_keys_args[@]}" > "$KEYS_JSON"
KEYS_CODE=$?
set -e
GH_OK="$(storyloop_json_get "$KEYS_JSON" githubToken.ok)"
GH_NAME="$(storyloop_json_get "$KEYS_JSON" githubToken.name)"
GH_SOURCE="$(storyloop_json_get "$KEYS_JSON" githubToken.source)"
if [ "$RAISE_PR" = 1 ] || { [ "$LEARN_FLAG" = 1 ] && [ "$NO_LEARN" != 1 ]; }; then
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
CLOSEOUT_SKILL="$(storyloop_closeout_skill_dir "$SCRIPT_DIR" || true)"

if [ "$DRY_RUN" = 1 ]; then
  echo "Models: SWE=$SWE_MODEL QE=$QE_MODEL PR=$PR_MODEL CI=$CI_MODEL CLOSEOUT=$CLOSEOUT_MODEL LEARN=$LEARN_MODEL"
  echo "Crew: SWE session=$(crew_field swe session) writes=$(crew_field swe writes); QE session=$(crew_field qe session) writes=$(crew_field qe writes); PR session=$(crew_field pr session) writes=$(crew_field pr writes); CI session=$(crew_field ci session) writes=$(crew_field ci writes); CLOSEOUT session=$(crew_field closeout session) writes=$(crew_field closeout writes); LEARN session=$(crew_field learn session) writes=$(crew_field learn writes)"
  if [ -f "$ASSET_ROOT/.story-loop.roster.yaml" ]; then
    echo "Asset roster overlay: $ASSET_ROOT/.story-loop.roster.yaml"
  else
    echo "Asset roster overlay: none"
  fi
  if [ -d "$ASSET_ROOT/.story-loop.crew" ]; then
    echo "Asset crew extensions: $ASSET_ROOT/.story-loop.crew"
  else
    echo "Asset crew extensions: none"
  fi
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
  echo
  echo "=== CLOSEOUT prompt (after QE PASS and CI PASS) ==="
  storyloop_closeout_prompt "<repo>" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" "https://github.com/owner/repo/pull/N" "<verified-sha>" "<workdir>" "story/$STORY_ID" "${CLOSEOUT_SKILL:-<story-closeout>}" "$PR_SKILL" "$MERGE_METHOD" "$MERGE_TIMEOUT" "$ALLOW_NO_CHECKS" "<repo>/.story-loop/runs/$STORY_ID" "<repo>/.story-loop/runs/$STORY_ID/agents/qe/01-round-1/report.json" "$AUTO_CLOSEOUT"
  echo
  echo "=== LEARN prompt (after the feature loop) ==="
  storyloop_learn_prompt "<learn-workdir>" "$STORY_ID" "<repo>/.story-loop/runs/$STORY_ID" "$CONFIG_JSON"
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
CURRENT_SPIN_DIR=""
CURRENT_PROMPT_FILE=""
CURRENT_REPLY_FILE=""
CURRENT_HANG_REPORT=""
LEARN_WORKDIR=""
LEARN_BRANCH=""
LEARN_BASE=""
LEARN_BASE_SHA=""
LESSON_PR_URL=""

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
  CURRENT_SPIN_DIR="$(storyloop_json_get "$STATE_PATH" currentSpinDir)"
  CURRENT_PROMPT_FILE="$(storyloop_json_get "$STATE_PATH" currentPromptFile)"
  CURRENT_REPLY_FILE="$(storyloop_json_get "$STATE_PATH" currentReplyFile)"
  CURRENT_HANG_REPORT="$(storyloop_json_get "$STATE_PATH" currentHangReportFile)"
  LEARN_WORKDIR="$(storyloop_json_get "$STATE_PATH" learnWorkdir)"
  LEARN_BRANCH="$(storyloop_json_get "$STATE_PATH" learnBranch)"
  LEARN_BASE="$(storyloop_json_get "$STATE_PATH" learnBase)"
  LEARN_BASE_SHA="$(storyloop_json_get "$STATE_PATH" learnBaseSha)"
  LESSON_PR_URL="$(storyloop_json_get "$STATE_PATH" lessonPrUrl)"
  [ -n "$ROUND" ] || ROUND=0
  [ -n "$CI_ROUND" ] || CI_ROUND=0
  [ -n "$CI_FIX_ROUND" ] || CI_FIX_ROUND=0
  [ -n "$HANG_RETRIES" ] || HANG_RETRIES=0
}

active_workdir() {
  case "$PHASE" in
    learning|raising-lesson-pr)
      if [ -n "$LEARN_WORKDIR" ]; then
        printf '%s' "$LEARN_WORKDIR"
        return
      fi
      ;;
    closing-out)
      printf '%s' "$ASSET_ROOT"
      return
      ;;
  esac
  printf '%s' "$WORKDIR"
}

spin_role_key() {
  case "$1" in
    SWE:*) echo swe ;;
    QE:*) echo qe ;;
    PR:*) echo pr ;;
    CI:*) echo ci ;;
    LEARN:*) echo learn ;;
    CLOSEOUT:*) echo closeout ;;
    *) echo swe ;;
  esac
}

spin_slug() {
  local label="$1"
  label="${label#*:}"
  printf '%s' "$label" | tr ':' '-'
}

unique_path() {
  local path="$1" dir base stem ext n candidate
  if [ ! -e "$path" ]; then
    printf '%s' "$path"
    return
  fi
  dir="$(dirname "$path")"
  base="$(basename "$path")"
  case "$base" in
    *.*) stem="${base%.*}"; ext=".${base##*.}" ;;
    *) stem="$base"; ext="" ;;
  esac
  n=2
  while :; do
    candidate="$dir/${stem}-${n}${ext}"
    if [ ! -e "$candidate" ]; then
      printf '%s' "$candidate"
      return
    fi
    n=$((n + 1))
  done
}

write_new_file() {
  local dest="$1"
  dest="$(unique_path "$dest")"
  cat > "$dest"
  printf '%s' "$dest"
}

copy_new_file() {
  local src="$1" dest="$2"
  dest="$(unique_path "$dest")"
  cp "$src" "$dest"
  printf '%s' "$dest"
}

begin_spin() {
  local label="$1" role slug seq dir
  role="$(spin_role_key "$label")"
  slug="$(spin_slug "$label")"
  mkdir -p "$RUN_DIR/agents/$role"
  seq="$(python3 - "$RUN_DIR/agents/$role" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
nums = []
if root.is_dir():
    for path in root.iterdir():
        if path.is_dir():
            prefix = path.name.split("-", 1)[0]
            if prefix.isdigit():
                nums.append(int(prefix))
print((max(nums) if nums else 0) + 1)
PY
)"
  dir="$RUN_DIR/agents/$role/$(printf '%02d' "$seq")-$slug"
  if [ -e "$dir" ]; then
    emit_stop "$EXIT_FAILED" "spin folder already exists: $dir"
  fi
  mkdir -p "$dir"
  save_patch "$(python3 - "$dir" "$label" <<'PY'
import json, sys
spin, label = sys.argv[1:3]
print(json.dumps({
    "currentSpinDir": spin,
    "currentSpinLabel": label,
    "currentPromptFile": spin + "/prompt.txt",
    "currentReplyFile": spin + "/reply.txt",
    "currentHangReportFile": spin + "/hang-report.json",
}))
PY
)"
}

current_prompt_file() {
  if [ -n "$CURRENT_PROMPT_FILE" ]; then
    printf '%s' "$CURRENT_PROMPT_FILE"
    return
  fi
  printf '%s' "$RUN_DIR/prompt.txt"
}

current_spin_dir() {
  if [ -n "$CURRENT_SPIN_DIR" ]; then
    printf '%s' "$CURRENT_SPIN_DIR"
    return
  fi
  printf '%s' "$RUN_DIR"
}

ensure_spin_dir() {
  if [ -n "$CURRENT_SPIN_DIR" ] && [ -d "$CURRENT_SPIN_DIR" ]; then
    return
  fi
  begin_spin "$AWAITING"
  if [ -f "$RUN_DIR/prompt.txt" ] && [ ! -f "$(current_spin_dir)/prompt.txt" ]; then
    copy_new_file "$RUN_DIR/prompt.txt" "$(current_spin_dir)/prompt.txt" >/dev/null
  fi
}

save_spin_reply() {
  local dest src_real dest_real
  dest="${CURRENT_REPLY_FILE:-$(current_spin_dir)/reply.txt}"
  src_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$AGENT_REPLY")"
  dest_real="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$dest")"
  if [ -f "$dest" ] && [ "$src_real" = "$dest_real" ]; then
    :
  elif [ -f "$dest" ]; then
    dest="$(copy_new_file "$AGENT_REPLY" "$dest")"
  else
    mkdir -p "$(dirname "$dest")"
    cp "$AGENT_REPLY" "$dest"
  fi
  save_patch "$(python3 - "$dest" <<'PY'
import json, sys
print(json.dumps({"currentReplyFile": sys.argv[1]}))
PY
)"
  printf '%s' "$dest"
}

latest_named_file() {
  local role="$1" name="$2" legacy="${3:-}" slug_prefix="${4:-}"
  python3 - "$RUN_DIR" "$role" "$name" "$legacy" "$slug_prefix" <<'PY'
from pathlib import Path
import sys
run, role, name, legacy, slug_prefix = sys.argv[1:6]
root = Path(run) / "agents" / role
found = []
if root.is_dir():
    for folder in root.iterdir():
        if not folder.is_dir():
            continue
        slug = folder.name.split("-", 1)[-1]
        if slug_prefix and not (slug == slug_prefix or slug.startswith(slug_prefix + "-")):
            continue
        path = folder / name
        if path.is_file():
            found.append(path)
if found:
    def sort_key(path):
        prefix = path.parent.name.split("-", 1)[0]
        return (int(prefix) if prefix.isdigit() else 0, path.parent.name, path.name)
    found.sort(key=sort_key)
    print(found[-1])
elif legacy and Path(legacy).is_file():
    print(legacy)
PY
}

write_spin_plain_report() {
  local src="$1" dest
  dest="$(unique_path "$(current_spin_dir)/report.json")"
  cp "$src" "$dest"
  printf '%s' "$dest"
}

write_spin_report() {
  local parsed="$1" dest
  dest="$(unique_path "$(current_spin_dir)/report.json")"
  python3 -c 'import json,sys; json.dump(json.load(open(sys.argv[1]))["report"], open(sys.argv[2],"w"), indent=2)' "$parsed" "$dest"
  printf '%s' "$dest"
}

qe_artifact_for_round() {
  local round="$1" name="$2" legacy="$3"
  python3 - "$RUN_DIR" "$round" "$name" "$legacy" <<'PY'
from pathlib import Path
import sys
run, round_, name, legacy = sys.argv[1:5]
root = Path(run) / "agents" / "qe"
found = []
if root.is_dir():
    for path in root.iterdir():
        if not path.is_dir():
            continue
        slug = path.name.split("-", 1)[-1]
        if slug == f"round-{round_}" or slug == f"round-{round_}-reformat":
            candidate = path / name
            if candidate.is_file():
                found.append(candidate)
if found:
    def sort_key(path):
        prefix = path.parent.name.split("-", 1)[0]
        return (int(prefix) if prefix.isdigit() else 0, path.parent.name, path.name)
    found.sort(key=sort_key)
    print(found[-1])
elif legacy and Path(legacy).is_file():
    print(legacy)
PY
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
  remaining="$(latest_named_file qe pending-defects.json "$RUN_DIR/pending-defects.json")"
  if [ "$qe_passed" = "true" ]; then
    storyloop_log "[DONE] $STORY_ID passed QE in round $ROUND"
  else
    storyloop_log "[DONE] $STORY_ID did not pass QE after $ROUND round(s); published with remaining defects"
  fi
  [ -n "$PR_URL" ] && storyloop_log "  pull request: $PR_URL"
  local merged lesson_url lesson_verdict
  merged="$(storyloop_json_get "$STATE_PATH" merged)"
  lesson_url="$(storyloop_json_get "$STATE_PATH" lessonPrUrl)"
  lesson_verdict="$(storyloop_json_get "$STATE_PATH" lessonVerdict)"
  if [ "$merged" = "true" ]; then
    storyloop_log "  closed out; pull the default branch before the next story if it was not fast-forwarded"
  elif [ -n "$BRANCH" ]; then
    storyloop_log "  review: git diff ${BASE_SHA:0:7}..$BRANCH"
    storyloop_log "  cleanup: git worktree remove $WORKDIR"
  fi
  if [ -n "$lesson_url" ]; then
    storyloop_log "  lesson pull request: $lesson_url"
    storyloop_log "  a person reviews the lesson pull request; this loop does not merge it"
  elif [ "$lesson_verdict" = "NONE" ]; then
    storyloop_log "  no reusable lessons; skipped the lesson pull request"
  fi
  python3 - "$STORY_ID" "$ROUND" "$PR_URL" "$BRANCH" "$WORKDIR" "$BASE_SHA" "$qe_passed" "$remaining" "$merged" "$lesson_url" "$lesson_verdict" <<'PY'
import json, os, sys
story, round_, url, branch, workdir, base, qe_passed, defects_path, merged, lesson_url, lesson_verdict = sys.argv[1:12]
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
    "lessonPrUrl": lesson_url or None,
    "lessonVerdict": lesson_verdict or None,
}, sys.stdout, indent=2)
print()
PY
  exit "$EXIT_PASS"
}

crew_role_key() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]'
}

spin_resume_for() {
  local role_lc="$1" reformat="${2:-}"
  if [ -n "$reformat" ]; then
    printf '%s' "$LAST_AGENT_ID"
    return
  fi
  if [ "$(crew_field "$role_lc" session)" = "resume" ] && [ "$role_lc" = "swe" ]; then
    printf '%s' "$SWE_AGENT_ID"
    return
  fi
  printf ''
}

emit_spin() {
  local label="$1" role="$2" model="$3" resume="${4:-}"
  local role_lc session writes prompt_file reply_file hang_file spin_comm
  role_lc="$(crew_role_key "$role")"
  session="$(crew_field "$role_lc" session)"
  writes="$(crew_field "$role_lc" writes)"
  local spin_dir
  spin_dir="$(active_workdir)"
  prompt_file="$(current_prompt_file)"
  spin_comm="$(current_spin_dir)"
  reply_file="$(unique_path "$spin_comm/reply.txt")"
  hang_file="$(unique_path "$spin_comm/hang-report.json")"
  save_patch "$(python3 - "$reply_file" "$hang_file" <<'PY'
import json, sys
print(json.dumps({"currentReplyFile": sys.argv[1], "currentHangReportFile": sys.argv[2]}))
PY
)"
  python3 - "$label" "$role" "$model" "$resume" "$prompt_file" "$spin_dir" "$RUN_DIR" "$STATE_PATH" \
    "$NO_WATCH" "$WATCH_INTERVAL" "$STALL_TIMEOUT" "$COMMAND_TIMEOUT" "$MAX_HANG_RETRIES" \
    "$SCRIPT_DIR/watch-agent.sh" "$SCRIPT_DIR/stop-hung.sh" "$MERGE_TIMEOUT" "$HANG_RETRIES" \
    "$session" "$writes" "$reply_file" "$hang_file" "$spin_comm" <<'PY'
import json, sys
(label, role, model, resume, prompt, workdir, rundir, state,
 no_watch, watch_interval, stall_timeout, command_timeout, max_hang_retries,
 watch_script, stop_script, merge_timeout, hang_retries, session, writes,
 reply, hang_report, spin_comm) = sys.argv[1:23]
watch = no_watch != "1"
json.dump({
    "action": "spin",
    "label": label,
    "role": role,
    "model": model,
    "promptFile": prompt,
    "replyFile": reply,
    "hangReportFile": hang_report,
    "spinDir": spin_comm,
    "workdir": workdir,
    "resume": resume or None,
    "session": session,
    "writes": writes,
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
  [ "$QUIET" = 1 ] || storyloop_log "[$label] prompt=$prompt_file workdir=$(active_workdir)"
  exit "$EXIT_PASS"
}

role_for_awaiting() {
  case "$1" in
    SWE:*) echo SWE ;;
    QE:*) echo QE ;;
    PR:*) echo PR ;;
    CI:*) echo CI ;;
    LEARN:*) echo LEARN ;;
    CLOSEOUT:*) echo CLOSEOUT ;;
    *) echo SWE ;;
  esac
}

model_for_role() {
  case "$1" in
    SWE) echo "$SWE_MODEL" ;;
    QE) echo "$QE_MODEL" ;;
    PR) echo "$PR_MODEL" ;;
    CI) echo "$CI_MODEL" ;;
    LEARN) echo "$LEARN_MODEL" ;;
    CLOSEOUT) echo "$CLOSEOUT_MODEL" ;;
    *) echo "$SWE_MODEL" ;;
  esac
}

resume_for_awaiting() {
  case "$1" in
    SWE:*) spin_resume_for swe ;;
    QE:*:reformat) spin_resume_for qe reformat ;;
    QE:*) spin_resume_for qe ;;
    PR:reformat) spin_resume_for pr reformat ;;
    PR:*) spin_resume_for pr ;;
    CI:*:reformat) spin_resume_for ci reformat ;;
    CI:*) spin_resume_for ci ;;
    LEARN:*:reformat) spin_resume_for learn reformat ;;
    LEARN:*) spin_resume_for learn ;;
    CLOSEOUT:reformat) spin_resume_for closeout reformat ;;
    CLOSEOUT:*) spin_resume_for closeout ;;
    *) echo "" ;;
  esac
}

recover_hung_agent() {
  local label="$AWAITING" role model resume next hang_copy spin original recover_prompt
  [ -n "$label" ] || emit_stop "$EXIT_STARTUP" "got --agent-hung but nothing is awaiting"
  [ -n "$AGENT_ID" ] || emit_stop "$EXIT_STARTUP" "--agent-id is required with --agent-hung"
  ensure_spin_dir
  next=$((HANG_RETRIES + 1))
  spin="$(current_spin_dir)"
  hang_copy="$(copy_new_file "$AGENT_HUNG" "$spin/hang-$next.json")"
  if [ "$next" -gt "$MAX_HANG_RETRIES" ]; then
    save_patch "$(python3 - "$next" "$AGENT_ID" <<'PY'
import json, sys
print(json.dumps({"hangRetries": int(sys.argv[1]), "lastAgentId": sys.argv[2]}))
PY
)"
    emit_stop "$EXIT_FAILED" "agent $label stayed hung after $MAX_HANG_RETRIES recoveries. See $hang_copy. Inspect the workdir, then --resume."
  fi
  original="$spin/original-prompt.txt"
  if [ ! -f "$original" ]; then
    if [ -f "$spin/prompt.txt" ]; then
      copy_new_file "$spin/prompt.txt" "$original" >/dev/null
    elif [ -f "$RUN_DIR/prompt.txt" ]; then
      copy_new_file "$RUN_DIR/prompt.txt" "$original" >/dev/null
    fi
  fi
  role="$(role_for_awaiting "$label")"
  recover_prompt="$(unique_path "$spin/prompt-hang-$next.txt")"
  storyloop_hang_recover_prompt "$(active_workdir)" "$role" "$hang_copy" "$original" > "$recover_prompt"
  save_patch "$(python3 - "$AGENT_ID" "$next" "$role" "$recover_prompt" <<'PY'
import json, sys
agent, retries, role, prompt = sys.argv[1:5]
patch = {"lastAgentId": agent, "hangRetries": int(retries), "currentPromptFile": prompt}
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
  save_patch '{"hangRetries":0}'
}

write_spin_prompt() {
  local dest
  dest="$(current_prompt_file)"
  dest="$(unique_path "$dest")"
  cat > "$dest"
  if [ "$dest" != "$(current_prompt_file)" ]; then
    save_patch "$(python3 - "$dest" <<'PY'
import json, sys
print(json.dumps({"currentPromptFile": sys.argv[1]}))
PY
)"
  fi
}

write_and_spin_swe() {
  local label="$1" kind="$2" defects
  reset_hang_state
  begin_spin "$label"
  if [ "$kind" = "implement" ]; then
    storyloop_swe_implement_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" | write_spin_prompt
  elif [ "$kind" = "continue" ]; then
    storyloop_swe_continue_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" | write_spin_prompt
  elif [ "$kind" = "fix" ]; then
    defects="$(unique_path "$(current_spin_dir)/defects.json")"
    storyloop_json_get "$STATE_PATH" pendingDefects > "$defects"
    storyloop_swe_fix_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$ROUND" "$defects" "$CONFIG_JSON" | write_spin_prompt
  else
    defects="$(unique_path "$(current_spin_dir)/defects.json")"
    storyloop_json_get "$STATE_PATH" pendingDefects > "$defects"
    storyloop_swe_ci_fix_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CI_FIX_ROUND" "$defects" "$CONFIG_JSON" "$PR_URL" | write_spin_prompt
  fi
  save_patch "$(python3 - "$label" <<'PY'
import json, sys
print(json.dumps({"awaiting": sys.argv[1]}))
PY
)"
  emit_spin "$label" "SWE" "$SWE_MODEL" "$(spin_resume_for swe)"
}

write_and_spin_qe() {
  local round="$1" reformat="${2:-}" static_file
  reset_hang_state
  if [ -n "$reformat" ]; then
    begin_spin "QE:round-$round:reformat"
    storyloop_qe_reformat_prompt "$WORKDIR" | write_spin_prompt
    save_patch "$(python3 - "$round" <<'PY'
import json, sys
print(json.dumps({"awaiting": "QE:round-%s:reformat" % sys.argv[1]}))
PY
)"
    emit_spin "QE:round-$round:reformat" "QE" "$QE_MODEL" "$(spin_resume_for qe reformat)"
  fi
  begin_spin "QE:round-$round"
  static_file="$(unique_path "$(current_spin_dir)/static.json")"
  storyloop_py static_checks "$WORKDIR" "$BASE_SHA" "$CONFIG_JSON" > "$static_file"
  local n
  n="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$static_file")"
  storyloop_log "[Static] $n violation(s)"
  local tracked=""
  if [ "$(crew_field qe writes)" = "false" ]; then
    tracked="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
  fi
  save_patch "$(python3 - "$tracked" "$round" "$static_file" <<'PY'
import json, sys
print(json.dumps({"qeTracked": sys.argv[1], "awaiting": "QE:round-%s" % sys.argv[2], "currentStaticFile": sys.argv[3]}))
PY
)"
  storyloop_qe_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" "$BASE_SHA" "$round" "$static_file" | write_spin_prompt
  emit_spin "QE:round-$round" "QE" "$QE_MODEL" "$(spin_resume_for qe)"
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
  commit_story_work "$STORY_ID: implementation after $ROUND QE rounds (remaining defects)"
  if [ "$(storyloop_json_get "$STATE_PATH" raisePr)" = "true" ]; then
    save_patch '{"phase":"raising-pr","awaiting":""}'
  else
    finish_feature_loop
  fi
  load_state_vars
}

write_and_spin_pr() {
  local reformat="${1:-}" defects=""
  reset_hang_state
  if [ -n "$reformat" ]; then
    begin_spin "PR:reformat"
    storyloop_pr_reformat_prompt "$WORKDIR" | write_spin_prompt
    save_patch '{"awaiting":"PR:reformat"}'
    emit_spin "PR:reformat" "PR" "$PR_MODEL" "$(spin_resume_for pr reformat)"
  fi
  begin_spin "PR:raise"
  if [ "$(storyloop_json_get "$STATE_PATH" qePassed)" = "false" ]; then
    defects="$(unique_path "$(current_spin_dir)/defects.json")"
    storyloop_json_get "$STATE_PATH" pendingDefects > "$defects"
  fi
  storyloop_pr_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$BASE_SHA" "$BRANCH" "$PR_SKILL" "$defects" "$CONFIG_JSON" | write_spin_prompt
  save_patch '{"awaiting":"PR:raise"}'
  emit_spin "PR:raise" "PR" "$PR_MODEL" "$(spin_resume_for pr)"
}

write_and_spin_ci() {
  local round="$1" reformat="${2:-}"
  reset_hang_state
  if [ -n "$reformat" ]; then
    begin_spin "CI:round-$round:reformat"
    storyloop_ci_reformat_prompt "$WORKDIR" | write_spin_prompt
    save_patch "$(python3 - "$round" <<'PY'
import json, sys
print(json.dumps({"awaiting": "CI:round-%s:reformat" % sys.argv[1]}))
PY
)"
    emit_spin "CI:round-$round:reformat" "CI" "$CI_MODEL" "$(spin_resume_for ci reformat)"
  fi
  begin_spin "CI:round-$round"
  local tracked=""
  if [ "$(crew_field ci writes)" = "false" ]; then
    tracked="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
  fi
  save_patch "$(python3 - "$tracked" "$round" <<'PY'
import json, sys
print(json.dumps({"ciTracked": sys.argv[1], "ciRound": int(sys.argv[2]), "awaiting": "CI:round-%s" % sys.argv[2]}))
PY
)"
  storyloop_ci_prompt "$WORKDIR" "$STORY_ID" "$STORY_FILE" "$PR_URL" "$BRANCH" "$MERGE_TIMEOUT" "$CONFIG_JSON" "$round" "$PR_SKILL" | write_spin_prompt
  emit_spin "CI:round-$round" "CI" "$CI_MODEL" "$(spin_resume_for ci)"
}

should_learn() {
  if [ "$NO_LEARN" = 1 ]; then
    return 1
  fi
  if [ "$(storyloop_json_get "$STATE_PATH" noLearn)" = "true" ]; then
    return 1
  fi
  local raise_pr merged qe_passed learn_requested
  raise_pr="$(storyloop_json_get "$STATE_PATH" raisePr)"
  merged="$(storyloop_json_get "$STATE_PATH" merged)"
  qe_passed="$(storyloop_json_get "$STATE_PATH" qePassed)"
  learn_requested="$(storyloop_json_get "$STATE_PATH" learnRequested)"
  if [ "$raise_pr" != "true" ]; then
    if [ "$learn_requested" = "true" ] && [ "$GH_OK" = "true" ]; then
      return 0
    fi
    return 1
  fi
  if [ "$merged" = "true" ]; then
    return 0
  fi
  if [ "$(storyloop_json_get "$STATE_PATH" closeoutDone)" = "true" ]; then
    return 0
  fi
  if [ "$qe_passed" = "false" ]; then
    return 0
  fi
  if [ "$learn_requested" = "true" ]; then
    return 0
  fi
  return 1
}

finish_feature_loop() {
  if should_learn; then
    save_patch '{"phase":"learning","awaiting":""}'
    return
  fi
  save_patch '{"phase":"done","awaiting":""}'
}

check_lesson_pr_conflict() {
  local list_json="" other=""
  if [ -n "$PR_SKILL" ] && [ -f "$PR_SKILL/scripts/gh-with-token.sh" ]; then
    list_json="$(cd "$ASSET_ROOT" && bash "$PR_SKILL/scripts/gh-with-token.sh" pr list --state open --json headRefName,url 2>/dev/null || true)"
  fi
  [ -n "$list_json" ] || return 0
  other="$(python3 - "$LEARN_BRANCH" "$list_json" <<'PY'
import json, sys
branch, raw = sys.argv[1], sys.argv[2]
try:
    items = json.loads(raw)
except json.JSONDecodeError:
    sys.exit(0)
urls = []
for item in items if isinstance(items, list) else []:
    head = item.get("headRefName") or ""
    if head != branch and head.startswith("crew/lessons-"):
        urls.append(item.get("url") or head)
print(" ".join(urls))
PY
)"
  if [ -n "$other" ]; then
    emit_stop "$EXIT_FAILED" "another lesson pull request is already open and could conflict: $other. Review or close it, then --resume. Do not force-push."
  fi
}

prepare_learn_worktree() {
  local default_branch start_ref
  default_branch="$(storyloop_default_branch "$ASSET_ROOT" || true)"
  [ -n "$default_branch" ] || emit_stop "$EXIT_FAILED" "cannot resolve the default branch for the lesson worktree"
  if git -C "$ASSET_ROOT" remote get-url origin >/dev/null 2>&1; then
    git -C "$ASSET_ROOT" fetch origin "$default_branch" >/dev/null 2>&1 || true
  fi
  start_ref="$(storyloop_default_start_ref "$ASSET_ROOT" "$default_branch" || true)"
  [ -n "$start_ref" ] || emit_stop "$EXIT_FAILED" "cannot find $default_branch to create the lesson worktree"
  LEARN_BRANCH="crew/lessons-$STORY_ID"
  LEARN_WORKDIR="$(cd "$(dirname "$ASSET_ROOT")" && pwd)/$(basename "$ASSET_ROOT").worktrees/lessons-$STORY_ID"
  LEARN_BASE="$default_branch"
  check_lesson_pr_conflict
  if [ -n "$BRANCH" ] && [ "$LEARN_BRANCH" = "$BRANCH" ]; then
    emit_stop "$EXIT_FAILED" "lesson branch must not be the story branch"
  fi
  storyloop_create_learn_worktree "$ASSET_ROOT" "$LEARN_WORKDIR" "$LEARN_BRANCH" "$start_ref"
  LEARN_BASE_SHA="$(storyloop_head_sha "$LEARN_WORKDIR")"
  local current
  current="$(git -C "$LEARN_WORKDIR" rev-parse --abbrev-ref HEAD)"
  if [ "$current" = "$default_branch" ]; then
    emit_stop "$EXIT_FAILED" "lesson worktree is on the default branch; refusing to write lessons there"
  fi
  if [ -n "$BRANCH" ] && [ "$current" = "$BRANCH" ]; then
    emit_stop "$EXIT_FAILED" "lesson worktree is on the story branch; refusing to write lessons there"
  fi
  save_patch "$(python3 - "$LEARN_WORKDIR" "$LEARN_BRANCH" "$LEARN_BASE" "$LEARN_BASE_SHA" <<'PY'
import json, sys
print(json.dumps({
    "learnWorkdir": sys.argv[1],
    "learnBranch": sys.argv[2],
    "learnBase": sys.argv[3],
    "learnBaseSha": sys.argv[4],
}))
PY
)"
}

assert_learn_crew_only() {
  local base="${1:-}" code=0
  set +e
  if [ -n "$base" ]; then
    python3 "$SCRIPT_DIR/crew.py" crew-paths-ok "$LEARN_WORKDIR" "$base" >/dev/null
  else
    python3 "$SCRIPT_DIR/crew.py" crew-paths-ok "$LEARN_WORKDIR" >/dev/null
  fi
  code=$?
  set -e
  if [ "$code" != 0 ]; then
    emit_stop "$EXIT_FAILED" "learn worktree changed paths outside .story-loop.crew/"
  fi
}

assert_learn_clean() {
  if ! storyloop_is_clean "$LEARN_WORKDIR" '^\.story-loop/'; then
    emit_stop "$EXIT_FAILED" "LEARN proposal changed the worktree. The proposal step is read-only."
  fi
}

write_and_spin_learn() {
  local reformat="${1:-}"
  reset_hang_state
  if [ -z "$LEARN_WORKDIR" ] || [ ! -d "$LEARN_WORKDIR" ]; then
    prepare_learn_worktree
  fi
  if [ -n "$reformat" ]; then
    begin_spin "LEARN:propose:reformat"
    storyloop_learn_reformat_prompt "$LEARN_WORKDIR" | write_spin_prompt
    save_patch '{"awaiting":"LEARN:propose:reformat"}'
    emit_spin "LEARN:propose:reformat" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn reformat)"
  fi
  begin_spin "LEARN:propose"
  assert_learn_clean
  storyloop_learn_prompt "$LEARN_WORKDIR" "$STORY_ID" "$RUN_DIR" "$CONFIG_JSON" | write_spin_prompt
  save_patch '{"awaiting":"LEARN:propose"}'
  emit_spin "LEARN:propose" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn)"
}

publish_accepted_lessons() {
  python3 "$SCRIPT_DIR/crew.py" append-lessons "$LEARN_WORKDIR" "$(latest_named_file learn report.json "$RUN_DIR/lesson-proposal.json" propose)" > "$(unique_path "$RUN_DIR/lesson-append.json")"
  assert_learn_crew_only "$LEARN_BASE_SHA"
  if storyloop_commit_crew "$LEARN_WORKDIR" "$STORY_ID: crew lessons"; then
    storyloop_log "[Git] committed lessons on $LEARN_BRANCH"
  else
    storyloop_log "[Git] no new lesson files to commit"
  fi
  assert_learn_crew_only "$LEARN_BASE_SHA"
}

write_and_spin_learn_pr() {
  local reformat="${1:-}"
  reset_hang_state
  if [ -z "$LEARN_WORKDIR" ] || [ ! -d "$LEARN_WORKDIR" ]; then
    emit_stop "$EXIT_FAILED" "lesson worktree is missing; --resume to recreate it"
  fi
  if [ -n "$reformat" ]; then
    begin_spin "LEARN:raise-pr:reformat"
    storyloop_learn_pr_reformat_prompt "$LEARN_WORKDIR" | write_spin_prompt
    save_patch '{"awaiting":"LEARN:raise-pr:reformat"}'
    emit_spin "LEARN:raise-pr:reformat" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn reformat)"
  fi
  begin_spin "LEARN:raise-pr"
  check_lesson_pr_conflict
  storyloop_learn_pr_prompt "$LEARN_WORKDIR" "$STORY_ID" "$LEARN_BRANCH" "$LEARN_BASE" "$(latest_named_file learn report.json "$RUN_DIR/lesson-proposal.json" propose)" "$PR_SKILL" "$CONFIG_JSON" | write_spin_prompt
  save_patch '{"awaiting":"LEARN:raise-pr"}'
  emit_spin "LEARN:raise-pr" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn)"
}

latest_qe_report() {
  local n="$ROUND" path
  while [ "$n" -ge 1 ]; do
    path="$(qe_artifact_for_round "$n" report.json "$RUN_DIR/qe-round-$n.json")"
    if [ -n "$path" ]; then
      printf '%s' "$path"
      return
    fi
    n=$((n - 1))
  done
  printf '%s' ""
}

closeout_is_authorized() {
  [ "$(storyloop_json_get "$STATE_PATH" mergeConfirmed)" = "true" ] && return 0
  [ "$(storyloop_json_get "$STATE_PATH" autoCloseout)" = "true" ] && return 0
  return 1
}

closeout_retry_cmd() {
  if [ "$(storyloop_json_get "$STATE_PATH" autoCloseout)" = "true" ]; then
    printf '%s' '--resume'
  else
    printf '%s' '--resume --confirm-merge'
  fi
}

ask_human_to_confirm_merge() {
  storyloop_log "[runner] $STORY_ID passed QE and CI. Ask the human to confirm merge of $PR_URL."
  storyloop_log "  After they confirm, re-run with --resume --confirm-merge. Do not invent a yes."
  python3 - "$PR_URL" "$STORY_ID" <<'PY'
import json, sys
url, story = sys.argv[1:3]
json.dump({
    "action": "stop",
    "code": 5,
    "awaitingHumanConfirm": True,
    "prUrl": url,
    "storyId": story,
    "message": "QE and CI passed. Ask the human to confirm merge of %s. After they confirm, re-run with --resume --confirm-merge. Do not invent a yes." % url,
}, sys.stdout, indent=2)
print()
PY
  exit "$EXIT_MERGE"
}

write_and_spin_closeout() {
  local reformat="${1:-}"
  local auto_closeout=0
  reset_hang_state
  if [ -z "$CLOSEOUT_SKILL" ]; then
    emit_stop "$EXIT_STARTUP" "story-closeout skill is not installed next to this skill. Install it, then $(closeout_retry_cmd)."
  fi
  if [ "$(storyloop_json_get "$STATE_PATH" autoCloseout)" = "true" ]; then
    auto_closeout=1
  fi
  if [ -n "$reformat" ]; then
    begin_spin "CLOSEOUT:reformat"
    storyloop_closeout_reformat_prompt "$ASSET_ROOT" | write_spin_prompt
    save_patch '{"awaiting":"CLOSEOUT:reformat"}'
    emit_spin "CLOSEOUT:reformat" "CLOSEOUT" "$CLOSEOUT_MODEL" "$(spin_resume_for closeout reformat)"
  fi
  begin_spin "CLOSEOUT:run"
  local verified qe_report
  verified="$(storyloop_json_get "$STATE_PATH" verifiedSha)"
  qe_report="$(latest_qe_report)"
  storyloop_closeout_prompt "$ASSET_ROOT" "$STORY_ID" "$STORY_FILE" "$CONFIG_JSON" "$PR_URL" "$verified" "$WORKDIR" "$BRANCH" "$CLOSEOUT_SKILL" "$PR_SKILL" "$MERGE_METHOD" "$MERGE_TIMEOUT" "$ALLOW_NO_CHECKS" "$RUN_DIR" "$qe_report" "$auto_closeout" | write_spin_prompt
  save_patch '{"awaiting":"CLOSEOUT:run"}'
  emit_spin "CLOSEOUT:run" "CLOSEOUT" "$CLOSEOUT_MODEL" "$(spin_resume_for closeout)"
}

init_state() {
  local workdir="$1" branch="${2:-}"
  local sha
  sha="${BASE_OVERRIDE:-$(storyloop_head_sha "$workdir")}"
  local phase="implementing"
  [ "$QE_ONLY" = 1 ] && phase="verifying"
  python3 - "$STATE_PATH" "$STORY_ID" "$sha" "$workdir" "$branch" "$phase" "$MAX_ROUNDS" "$SWE_MODEL" "$QE_MODEL" "$PR_MODEL" "$CI_MODEL" "$LEARN_MODEL" "$CLOSEOUT_MODEL" "$COMMIT" "$RAISE_PR" "$IN_PLACE" "$MERGE" "$LEARN_FLAG" "$NO_LEARN" "$AUTO_CLOSEOUT" <<'PY'
import json, sys
path, story, sha, workdir, branch, phase, rounds, swe, qe, pr, ci, learn, closeout, commit, raise_pr, in_place, merge, learn_flag, no_learn, auto_closeout = sys.argv[1:21]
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
    "learnModel": learn,
    "closeoutModel": closeout,
    "commit": commit == "1",
    "raisePr": raise_pr == "1",
    "inPlace": in_place == "1",
    "merge": merge == "1",
    "autoCloseout": auto_closeout == "1",
    "learnRequested": learn_flag == "1",
    "noLearn": no_learn == "1",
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
  if [ ! -d "$WORKDIR" ] && [ "$PHASE" != "done" ] && [ "$PHASE" != "closing-out" ] && [ "$PHASE" != "learning" ] && [ "$PHASE" != "raising-lesson-pr" ]; then
    emit_stop "$EXIT_PREFLIGHT" "working directory $WORKDIR from the earlier run is gone"
  fi
  if [ "$PHASE" = "learning" ] || [ "$PHASE" = "raising-lesson-pr" ]; then
    if [ -n "$LEARN_WORKDIR" ] && [ ! -d "$LEARN_WORKDIR" ]; then
      emit_stop "$EXIT_PREFLIGHT" "lesson working directory $LEARN_WORKDIR from the earlier run is gone"
    fi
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
if [ "$CONFIRM_MERGE" = 1 ]; then
  if [ "$RESUME" != 1 ]; then
    emit_stop "$EXIT_STARTUP" "--confirm-merge requires --resume"
  fi
  case "$PHASE" in
    awaiting-merge-confirm|merging|closing-out) ;;
    *) emit_stop "$EXIT_STARTUP" "--confirm-merge is only valid after QE PASS and CI PASS, while waiting for a human" ;;
  esac
  save_patch '{"mergeConfirmed":true,"phase":"closing-out","awaiting":""}'
fi
if [ "$AUTO_CLOSEOUT" = 1 ]; then
  save_patch '{"autoCloseout":true}'
  case "$PHASE" in
    awaiting-merge-confirm|merging|closing-out)
      save_patch '{"phase":"closing-out","awaiting":""}'
      ;;
  esac
fi
if [ "$NO_LEARN" = 1 ]; then
  save_patch '{"noLearn":true}'
fi
if [ "$LEARN_FLAG" = 1 ]; then
  save_patch '{"learnRequested":true}'
fi

# Resume may raise the round cap stored in state.
if [ -n "$(storyloop_json_get "$STATE_PATH" maxRounds)" ]; then
  MAX_ROUNDS="$(storyloop_json_get "$STATE_PATH" maxRounds)"
fi
SWE_MODEL="$(storyloop_json_get "$STATE_PATH" sweModel)"
QE_MODEL="$(storyloop_json_get "$STATE_PATH" qeModel)"
PR_MODEL="$(storyloop_json_get "$STATE_PATH" prModel)"
[ -n "$SWE_MODEL" ] || SWE_MODEL="$(crew_field swe model)"
[ -n "$QE_MODEL" ] || QE_MODEL="$(crew_field qe model)"
[ -n "$PR_MODEL" ] || PR_MODEL="$(crew_field pr model)"
CI_MODEL="$(storyloop_json_get "$STATE_PATH" ciModel)"
[ -n "$CI_MODEL" ] || CI_MODEL="$(crew_field ci model)"
LEARN_MODEL="$(storyloop_json_get "$STATE_PATH" learnModel)"
[ -n "$LEARN_MODEL" ] || LEARN_MODEL="$(crew_field learn model)"
CLOSEOUT_MODEL="$(storyloop_json_get "$STATE_PATH" closeoutModel)"
[ -n "$CLOSEOUT_MODEL" ] || CLOSEOUT_MODEL="$(crew_field closeout model)"

storyloop_log "[runner] $STORY_ID workdir=$WORKDIR base=${BASE_SHA:0:7} phase=$PHASE"

process_reply() {
  local label="$AWAITING" raw report pending
  [ -n "$label" ] || emit_stop "$EXIT_STARTUP" "got --agent-reply but nothing is awaiting"
  [ -n "$AGENT_ID" ] || emit_stop "$EXIT_STARTUP" "--agent-id is required with --agent-reply"
  ensure_spin_dir
  raw="$(save_spin_reply)"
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
      local round
      round="${label#QE:round-}"
      round="${round%:reformat}"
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
      report="$(write_spin_report "$TMP/qe-parsed.json")"
      local after
      after="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
      if [ "$(crew_field qe writes)" = "false" ] && [ -n "$QE_TRACKED" ] && [ "$after" != "$QE_TRACKED" ]; then
        emit_stop "$EXIT_FAILED" "QE round $round changed tracked files. Its verdict cannot be trusted. Inspect with git diff, undo, and re-run with --resume."
      fi
      local verdict criteria blocking static_file
      static_file="$(qe_artifact_for_round "$round" static.json "$RUN_DIR/static-round-$round.json")"
      if [ -z "$static_file" ] || [ ! -f "$static_file" ]; then
        static_file="$(unique_path "$(current_spin_dir)/static.json")"
        echo '[]' > "$static_file"
      fi
      verdict="$(storyloop_json_get "$report" verdict)"
      criteria="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["criteria"]))' "$report")"
      pending="$(unique_path "$(current_spin_dir)/pending-defects.json")"
      python3 - "$report" "$static_file" "$pending" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
static = json.load(open(sys.argv[2]))
pending = list(static) + list(report.get("defects") or [])
json.dump(pending, open(sys.argv[3], "w"), indent=2)
for u in report.get("criteria") or []:
    if u.get("status") == "unverifiable":
        print("  unverifiable: %s (%s)" % (u.get("criterion"), u.get("evidence")), file=sys.stderr)
PY
      blocking="$(python3 -c 'import json,sys; print(sum(1 for d in json.load(open(sys.argv[1])) if d.get("severity")!="minor"))' "$pending")"
      storyloop_log "[QE:round-$round] verdict=$verdict criteria=$criteria blocking=$blocking"
      if [ "$verdict" = "BLOCKED_ON_GATE" ]; then
        local gate
        gate="$(storyloop_json_get "$report" gateId)"
        save_patch "$(python3 - "$round" <<'PY'
import json, sys
print(json.dumps({"round": int(sys.argv[1]), "awaiting": ""}))
PY
)"
        emit_stop "$EXIT_GATE" "blocked on ${gate:-an open decision}. Record the answer, then run again with --resume."
      fi
      local effective static_n
      effective="$(storyloop_json_get "$TMP/qe-parsed.json" effectivePass)"
      static_n="$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$static_file" 2>/dev/null || echo 0)"
      if [ "$effective" = "true" ] && [ "$static_n" = "0" ]; then
        python3 - "$STATE_PATH" "$round" <<'PY'
import json, sys
st = json.load(open(sys.argv[1]))
st["round"] = int(sys.argv[2])
st["phase"] = "raising-pr"
st["pendingDefects"] = []
st["awaiting"] = ""
st["qePassed"] = True
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(st, indent=2) + "\n")
PY
        load_state_vars
        commit_story_work "$STORY_ID: implemented and verified (QE round $ROUND)"
      else
        python3 - "$STATE_PATH" "$round" "$pending" <<'PY'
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
' "$pending"
        if [ "$ROUND" -ge "$MAX_ROUNDS" ]; then
          enter_exhausted_publish
        fi
      fi
      ;;
    PR:raise|PR:reformat)
      set +e
      storyloop_py parse_pr "$raw" > "$TMP/pr-parsed.json"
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
      report="$(write_spin_plain_report "$TMP/pr-parsed.json")"
      local status url
      status="$(storyloop_json_get "$report" status)"
      url="$(storyloop_json_get "$report" url)"
      storyloop_log "[PR] status=$status${url:+ url=$url}"
      if [ "$status" = "failed" ]; then
        local err
        err="$(storyloop_json_get "$report" error)"
        emit_stop "$EXIT_FAILED" "opening the pull request failed: ${err:-see $report}"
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
      local round
      round="${label#CI:round-}"
      round="${round%:reformat}"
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
      report="$(write_spin_report "$TMP/ci-parsed.json")"
      local after
      after="$(storyloop_fingerprint "$WORKDIR" | awk '{print $1}')"
      if [ "$(crew_field ci writes)" = "false" ] && [ -n "$CI_TRACKED" ] && [ "$after" != "$CI_TRACKED" ]; then
        emit_stop "$EXIT_FAILED" "CI round $round changed tracked files. Its verdict cannot be trusted. Inspect with git diff, undo, and re-run with --resume."
      fi
      local verdict
      verdict="$(storyloop_json_get "$report" verdict)"
      storyloop_log "[CI:round-$round] verdict=$verdict"
      if [ "$verdict" = "PASS" ]; then
        local next="done"
        if [ "$(storyloop_json_get "$STATE_PATH" merge)" = "true" ] &&
           [ "$(storyloop_json_get "$STATE_PATH" qePassed)" = "true" ]; then
          if [ "$(storyloop_json_get "$STATE_PATH" autoCloseout)" = "true" ]; then
            next="closing-out"
          else
            next="awaiting-merge-confirm"
          fi
        elif should_learn; then
          next="learning"
        fi
        save_patch "$(python3 - "$round" "$next" <<'PY'
import json, sys
print(json.dumps({"ciRound": int(sys.argv[1]), "phase": sys.argv[2], "awaiting": "", "ciPassed": True, "pendingDefects": []}))
PY
)"
      else
        pending="$(unique_path "$(current_spin_dir)/pending-defects.json")"
        python3 - "$TMP/ci-parsed.json" "$pending" <<'PY'
import json, sys
parsed = json.load(open(sys.argv[1]))
json.dump(parsed.get("defects") or [], open(sys.argv[2], "w"), indent=2)
for d in parsed.get("defects") or []:
    print("  %s [blocker] %s" % (d.get("id"), d.get("observed", "")), file=sys.stderr)
PY
        local next_fix
        next_fix=$((CI_FIX_ROUND + 1))
        if [ "$next_fix" -gt "$MAX_ROUNDS" ]; then
          save_patch "$(python3 - "$round" "$pending" <<'PY'
import json, sys
print(json.dumps({"ciRound": int(sys.argv[1]), "phase": "checking-ci", "awaiting": "", "ciPassed": False, "pendingDefects": json.load(open(sys.argv[2]))}))
PY
)"
          emit_stop "$EXIT_MERGE" "CI still failing after $MAX_ROUNDS fix round(s). Pull request: $PR_URL. Fix it, then --resume."
        fi
        save_patch "$(python3 - "$round" "$next_fix" "$pending" <<'PY'
import json, sys
print(json.dumps({"ciRound": int(sys.argv[1]), "ciFixRound": int(sys.argv[2]), "phase": "fixing-ci", "awaiting": "", "ciPassed": False, "pendingDefects": json.load(open(sys.argv[3]))}))
PY
)"
      fi
      ;;
    LEARN:propose:reformat|LEARN:propose)
      set +e
      storyloop_py parse_learn "$raw" > "$TMP/learn-parsed.json"
      local parse_code=$?
      set -e
      if [ "$parse_code" != 0 ]; then
        case "$label" in
          *:reformat)
            emit_stop "$EXIT_FAILED" "LEARN agent gave no valid report: see $raw"
            ;;
          *)
            storyloop_log "[LEARN] report unreadable; asking once more"
            LAST_AGENT_ID="$AGENT_ID"
            write_and_spin_learn reformat
            ;;
        esac
      fi
      report="$(write_spin_plain_report "$TMP/learn-parsed.json")"
      assert_learn_clean
      local verdict report_story
      verdict="$(storyloop_json_get "$report" verdict)"
      report_story="$(storyloop_json_get "$report" storyId)"
      if [ "$report_story" != "$STORY_ID" ]; then
        emit_stop "$EXIT_FAILED" "LEARN report storyId $report_story does not match $STORY_ID"
      fi
      storyloop_log "[LEARN] verdict=$verdict"
      if [ "$verdict" = "NONE" ]; then
        save_patch '{"phase":"done","awaiting":"","lessonVerdict":"NONE"}'
      else
        publish_accepted_lessons
        if [ "$(storyloop_head_sha "$LEARN_WORKDIR")" = "$LEARN_BASE_SHA" ]; then
          storyloop_log "[LEARN] accepted lessons were already present; skipping the lesson pull request"
          save_patch '{"phase":"done","awaiting":"","lessonVerdict":"PROPOSE"}'
        else
          save_patch '{"phase":"raising-lesson-pr","awaiting":"","lessonVerdict":"PROPOSE"}'
        fi
      fi
      ;;
    LEARN:raise-pr|LEARN:raise-pr:reformat)
      set +e
      storyloop_py parse_pr "$raw" > "$TMP/lesson-pr-parsed.json"
      local parse_code=$?
      set -e
      if [ "$parse_code" != 0 ]; then
        case "$label" in
          LEARN:raise-pr:reformat)
            emit_stop "$EXIT_FAILED" "lesson PR agent gave no valid report: see $raw"
            ;;
          *)
            storyloop_log "[LEARN] lesson PR report unreadable; asking once more"
            LAST_AGENT_ID="$AGENT_ID"
            write_and_spin_learn_pr reformat
            ;;
        esac
      fi
      report="$(write_spin_plain_report "$TMP/lesson-pr-parsed.json")"
      assert_learn_crew_only "$LEARN_BASE_SHA"
      local status url
      status="$(storyloop_json_get "$report" status)"
      url="$(storyloop_json_get "$report" url)"
      storyloop_log "[LEARN] lesson PR status=$status${url:+ url=$url}"
      if [ "$status" = "failed" ]; then
        local err
        err="$(storyloop_json_get "$report" error)"
        emit_stop "$EXIT_FAILED" "opening the lesson pull request failed: ${err:-see $report}"
      fi
      save_patch "$(python3 - "$url" <<'PY'
import json, sys
print(json.dumps({"lessonPrUrl": sys.argv[1], "phase": "done", "awaiting": ""}))
PY
)"
      ;;
    CLOSEOUT:run|CLOSEOUT:reformat)
      set +e
      storyloop_py parse_closeout "$raw" > "$TMP/closeout-parsed.json"
      local parse_code=$?
      set -e
      if [ "$parse_code" != 0 ]; then
        case "$label" in
          CLOSEOUT:reformat)
            emit_stop "$EXIT_FAILED" "CLOSEOUT agent gave no valid report: see $raw"
            ;;
          *)
            storyloop_log "[CLOSEOUT] report unreadable; asking once more"
            LAST_AGENT_ID="$AGENT_ID"
            write_and_spin_closeout reformat
            ;;
        esac
      fi
      report="$(write_spin_plain_report "$TMP/closeout-parsed.json")"
      local close_status
      close_status="$(storyloop_json_get "$report" status)"
      storyloop_log "[CLOSEOUT] status=$close_status"
      if [ "$close_status" = "failed" ]; then
        local err
        err="$(storyloop_json_get "$report" error)"
        emit_stop "$EXIT_MERGE" "closeout failed: ${err:-see $report}. Pull request: $PR_URL. Fix it, then $(closeout_retry_cmd)."
      fi
      save_patch '{"merged":true,"closeoutDone":true,"awaiting":""}'
      finish_feature_loop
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
  if [ ! -f "$(current_prompt_file)" ]; then
    emit_stop "$EXIT_FAILED" "awaiting $AWAITING but the spin prompt is missing; delete $RUN_DIR and start over"
  fi
  case "$AWAITING" in
    SWE:*) emit_spin "$AWAITING" "SWE" "$SWE_MODEL" "$(spin_resume_for swe)" ;;
    QE:*:reformat) emit_spin "$AWAITING" "QE" "$QE_MODEL" "$(spin_resume_for qe reformat)" ;;
    QE:*) emit_spin "$AWAITING" "QE" "$QE_MODEL" "$(spin_resume_for qe)" ;;
    PR:reformat) emit_spin "$AWAITING" "PR" "$PR_MODEL" "$(spin_resume_for pr reformat)" ;;
    PR:*) emit_spin "$AWAITING" "PR" "$PR_MODEL" "$(spin_resume_for pr)" ;;
    CI:*:reformat) emit_spin "$AWAITING" "CI" "$CI_MODEL" "$(spin_resume_for ci reformat)" ;;
    CI:*) emit_spin "$AWAITING" "CI" "$CI_MODEL" "$(spin_resume_for ci)" ;;
    LEARN:propose:reformat) emit_spin "$AWAITING" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn reformat)" ;;
    LEARN:propose) emit_spin "$AWAITING" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn)" ;;
    LEARN:raise-pr:reformat) emit_spin "$AWAITING" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn reformat)" ;;
    LEARN:raise-pr) emit_spin "$AWAITING" "LEARN" "$LEARN_MODEL" "$(spin_resume_for learn)" ;;
    CLOSEOUT:reformat) emit_spin "$AWAITING" "CLOSEOUT" "$CLOSEOUT_MODEL" "$(spin_resume_for closeout reformat)" ;;
    CLOSEOUT:*) emit_spin "$AWAITING" "CLOSEOUT" "$CLOSEOUT_MODEL" "$(spin_resume_for closeout)" ;;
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
      commit_story_work "$STORY_ID: implemented and verified (QE round $ROUND)"
      save_patch '{"phase":"raising-pr","awaiting":"","qePassed": true}'
      advance
      return
      ;;
    raising-pr)
      if [ "$(storyloop_json_get "$STATE_PATH" raisePr)" != "true" ]; then
        finish_feature_loop
        load_state_vars
        if [ "$PHASE" = "done" ]; then
          emit_done
        fi
        advance
        return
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
    merging|awaiting-merge-confirm)
      if [ "$(storyloop_json_get "$STATE_PATH" merge)" != "true" ]; then
        finish_feature_loop
        load_state_vars
        if [ "$PHASE" = "done" ]; then
          emit_done
        fi
        advance
        return
      fi
      if ! closeout_is_authorized; then
        save_patch '{"phase":"awaiting-merge-confirm","awaiting":""}'
        ask_human_to_confirm_merge
      fi
      save_patch '{"phase":"closing-out","awaiting":""}'
      write_and_spin_closeout
      ;;
    closing-out)
      if ! closeout_is_authorized; then
        save_patch '{"phase":"awaiting-merge-confirm","awaiting":""}'
        ask_human_to_confirm_merge
      fi
      write_and_spin_closeout
      ;;
    learning)
      write_and_spin_learn
      ;;
    raising-lesson-pr)
      write_and_spin_learn_pr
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
