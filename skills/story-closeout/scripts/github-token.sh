#!/bin/bash
# Export GH_TOKEN into the current shell without printing it.
# Source this file from another script. Do not execute it, and do not enable xtrace.
#
# Resolution order:
#   1. GH_TOKEN already in the environment
#   2. GH_TOKEN in <repo>/.env or <repo>/.env.local
# No other variable is used as a GitHub token.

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

_load_github_token() {
  if [ -n "${GH_TOKEN:-}" ]; then
    GH_TOKEN_SOURCE="environment"
    return 0
  fi

  local root file value
  root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -z "$root" ]; then
    GH_TOKEN_SOURCE=""
    return 1
  fi

  for file in "$root/.env" "$root/.env.local"; do
    [ -f "$file" ] || continue
    value="$(python3 - "$file" << 'PY'
import sys
path = sys.argv[1]
with open(path, encoding="utf-8", errors="replace") as handle:
    for raw in handle:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):].strip()
        if "=" not in line:
            continue
        name, val = line.split("=", 1)
        name = name.strip()
        if name != "GH_TOKEN":
            continue
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
            val = val[1:-1]
        if val:
            sys.stdout.write(val)
            break
PY
)"
    if [ -n "$value" ]; then
      export GH_TOKEN="$value"
      unset value
      case "$file" in
        *.local) GH_TOKEN_SOURCE=".env.local" ;;
        *) GH_TOKEN_SOURCE=".env" ;;
      esac
      return 0
    fi
  done

  GH_TOKEN_SOURCE=""
  return 1
}

_load_github_token
