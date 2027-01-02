#!/bin/bash
# Export GH_TOKEN into the current shell without printing it.
# Source this file from another script. Do not execute it, and do not enable xtrace.
#
# Resolution order:
#   1. GitHub App credentials, when they are fully filled in
#   2. GH_TOKEN already in the environment
#   3. GH_TOKEN in <repo>/.env or <repo>/.env.local
# Partial GitHub App placeholders fail closed so a half-filled App config
# cannot silently post as the human user.

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  echo "error: source scripts/github-token.sh from another script; do not execute it" >&2
  exit 1
fi

case "$-" in
  *x*)
    echo "error: refusing to load a GitHub token with shell tracing enabled" >&2
    return 1
    ;;
esac

_COMMS_TOKEN_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_load_pat_token() {
  local value source
  value="$(python3 "$_COMMS_TOKEN_SCRIPT_DIR/comms_config.py" capture-gh-token)" || {
    GH_TOKEN_SOURCE=""
    return 1
  }
  source="$(python3 - "$_COMMS_TOKEN_SCRIPT_DIR" <<'PY'
import json, subprocess, sys
raw = subprocess.check_output(
    [sys.executable, sys.argv[1] + "/comms_config.py", "status"],
    text=True,
)
print(json.loads(raw)["githubToken"].get("source") or "environment")
PY
)"
  export GH_TOKEN="$value"
  unset value
  GH_TOKEN_SOURCE="${source:-environment}"
  COMMS_AUTH_MODE="pat"
  return 0
}

_load_app_token() {
  local minted token login
  minted="$(python3 "$_COMMS_TOKEN_SCRIPT_DIR/mint-app-token.py")" || return 1
  token="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' <<<"$minted")" || return 1
  login="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["login"])' <<<"$minted")" || return 1
  unset minted
  if [ -z "$token" ] || [ -z "$login" ]; then
    return 1
  fi
  export GH_TOKEN="$token"
  unset token
  COMMS_APP_LOGIN="$login"
  COMMS_AUTH_MODE="app"
  GH_TOKEN_SOURCE="github-app"
  return 0
}

_load_github_token() {
  local mode
  COMMS_AUTH_MODE=""
  COMMS_APP_LOGIN=""
  mode="$(python3 "$_COMMS_TOKEN_SCRIPT_DIR/comms_config.py" auth-mode)" || return 1
  case "$mode" in
    app)
      _load_app_token
      return $?
      ;;
    partial)
      echo "error: GitHub App placeholders are only partly filled. Set GITHUB_APP_ID, the private key, and GITHUB_NOTIFY_LOGIN in the github-agent-comms skill .env, or clear those placeholders to use GH_TOKEN." >&2
      return 1
      ;;
    pat|none)
      _load_pat_token
      return $?
      ;;
    *)
      echo "error: cannot determine GitHub auth mode" >&2
      return 1
      ;;
  esac
}

_load_github_token
