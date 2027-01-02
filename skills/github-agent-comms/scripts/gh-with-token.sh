#!/bin/bash
# Run gh with GitHub App auth or GH_TOKEN loaded. Secrets are not printed and are not passed as arguments.
# Usage: gh-with-token.sh <gh arguments>
set -u

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 1 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/github-token.sh" || {
  echo "error: fill the GitHub App placeholders in this skill, or set GH_TOKEN in the environment or .env. Do not run gh auth login." >&2
  exit 1
}

export GH_PROMPT_DISABLED=1
exec gh "$@"
