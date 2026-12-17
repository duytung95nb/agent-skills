#!/bin/bash
# Wrapper for the SWE <-> QE story loop. Run it from the root of the repository
# that contains the story. Installs the runner's own dependencies on first use.
#
# Usage: run-story-loop.sh <story-file-or-id> [options]   (see --help)
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

cleanup() { :; }
trap cleanup EXIT

if ! command -v node >/dev/null 2>&1; then
  echo "node is required (>= 22.13)." >&2
  exit 1
fi

NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
if [ "$NODE_MAJOR" -lt 22 ]; then
  echo "node >= 22.13 is required for @cursor/sdk; found $(node -v)." >&2
  exit 1
fi

if [ ! -x "$SCRIPT_DIR/node_modules/.bin/tsx" ]; then
  echo "Installing story-loop dependencies in $SCRIPT_DIR ..." >&2
  (cd "$SCRIPT_DIR" && npm install --no-audit --no-fund --loglevel=error) >&2
fi

exec "$SCRIPT_DIR/node_modules/.bin/tsx" "$SCRIPT_DIR/src/cli.ts" "$@"
