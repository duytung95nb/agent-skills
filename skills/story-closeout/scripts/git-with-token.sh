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
  default="$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
  default="${default#refs/remotes/origin/}"
  if [ -z "$default" ]; then
    if git rev-parse --verify --quiet origin/main >/dev/null; then
      default=main
    elif git rev-parse --verify --quiet origin/master >/dev/null; then
      default=master
    fi
  fi
  if [ -n "$default" ] && [ "$branch" = "$default" ]; then
    die "refusing to push the default branch $default"
  fi
fi

url="$(git remote get-url origin 2>/dev/null || true)"
https=""
case "$url" in
  git@github.com:*) https="https://github.com/${url#git@github.com:}" ;;
  ssh://git@github.com/*) https="https://github.com/${url#ssh://git@github.com/}" ;;
esac

cred='!gh auth git-credential'
if [ -n "$https" ]; then
  exec git -c "url.${https}.insteadOf=${url}" -c credential.helper= -c "credential.helper=${cred}" "$@"
fi
exec git -c credential.helper= -c "credential.helper=${cred}" "$@"
