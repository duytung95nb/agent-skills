#!/bin/bash
# Report whether GitHub App credentials or GH_TOKEN are set.
# Prints JSON with ok/source/name only. Never prints a secret.
#
# Usage: check-keys.sh [--repo <path>]
# Exit 0 when App auth or GH_TOKEN is ready, 1 when missing, 2 on misuse.
set -u

case "$-" in
  *x*)
    echo "error: refusing to check keys with shell tracing enabled" >&2
    exit 2
    ;;
esac

START="$(pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  echo "usage: check-keys.sh [--repo <path>]" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      [ "$#" -ge 2 ] || usage
      START="$2"
      shift 2
      ;;
    -h|--help) usage ;;
    *) echo "error: unknown argument" >&2; usage ;;
  esac
done

if [ ! -d "$START" ]; then
  echo "error: --repo path does not exist" >&2
  exit 2
fi

cd "$START" || exit 2
python3 "$SCRIPT_DIR/comms_config.py" status
exit $?
