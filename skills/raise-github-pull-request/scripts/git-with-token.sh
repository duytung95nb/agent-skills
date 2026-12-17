#!/bin/bash
# Run git against GitHub using GH_TOKEN, without writing git config and without
# putting the token in the remote URL.
#
# SSH remotes are rewritten to https for this command only. Credentials come from
# `gh auth git-credential`, which reads GH_TOKEN from the environment.
#
# Usage: git-with-token.sh push -u origin HEAD
#        git-with-token.sh fetch origin main
#        git-with-token.sh pull --ff-only
set -u

case "$-" in
  *x*) echo "error: refusing to run with shell tracing enabled" >&2; exit 1 ;;
esac

die() { echo "error: $*" >&2; exit 1; }

[ "$#" -gt 0 ] || die "usage: git-with-token.sh <git arguments>"

for arg in "$@"; do
  case "$arg" in
    --force|--force-with-lease|--force-with-lease=*|-f)
      die "refusing to force-push" ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/github-token.sh" || die "set GH_TOKEN in the environment or as GH_TOKEN in .env. Do not run gh auth login."

pushing=false
for arg in "$@"; do
  [ "$arg" = push ] && pushing=true
done

if [ "$pushing" = true ]; then
  branch="$(git branch --show-current 2>/dev/null || true)"
  [ -n "$branch" ] || die "detached HEAD; create a branch before pushing"
  default=""
  ref="$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  default="${ref#origin/}"
  if [ -z "$default" ]; then
    if git rev-parse --verify --quiet origin/main >/dev/null; then default=main
    elif git rev-parse --verify --quiet origin/master >/dev/null; then default=master
    fi
  fi
  if [ -n "$default" ]; then
    [ "$branch" != "$default" ] || die "refusing to push the default branch ($default)"
    for arg in "$@"; do
      case "$arg" in
        "$default"|"refs/heads/$default"|"HEAD:refs/heads/$default")
          die "refusing to push the default branch ($default)" ;;
      esac
    done
  fi
fi

export GIT_TERMINAL_PROMPT=0
export GH_PROMPT_DISABLED=1

exec git \
  -c credential.helper= \
  -c 'credential.helper=!gh auth git-credential' \
  -c url.https://github.com/.insteadOf=git@github.com: \
  -c url.https://github.com/.insteadOf=ssh://git@github.com/ \
  "$@"
