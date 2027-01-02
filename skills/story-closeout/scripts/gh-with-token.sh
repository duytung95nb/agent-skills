#!/bin/bash
# Run gh with GH_TOKEN loaded. The token is not printed and is not passed as an argument.
# Usage: gh-with-token.sh <gh arguments>
set -u

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 1 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/github-token.sh" || {
  echo "error: set GH_TOKEN in the environment or as GH_TOKEN in .env. Do not run gh auth login." >&2
  exit 1
}

export GH_PROMPT_DISABLED=1
exec gh "$@"
