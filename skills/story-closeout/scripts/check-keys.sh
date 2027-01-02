#!/bin/bash
# Report whether GH_TOKEN is set. Prints JSON with ok/source/name only. Never prints a secret.
#
# Usage: check-keys.sh [--repo <path>]
# Exit 0 when GH_TOKEN is set, 1 when it is missing, 2 on misuse.
set -u

case "$-" in
  *x*)
    echo "error: refusing to check keys with shell tracing enabled" >&2
    exit 2
    ;;
esac

START="$(pwd)"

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

dotenv_has() {
  local file="$1" want="$2" line name val
  [ -f "$file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -z "$line" ] && continue
    case "$line" in \#*) continue ;; esac
    case "$line" in
      export\ *)
        line="${line#export }"
        line="${line#"${line%%[![:space:]]*}"}"
        ;;
    esac
    case "$line" in
      *=*) ;;
      *) continue ;;
    esac
    name="${line%%=*}"
    name="${name%"${name##*[![:space:]]}"}"
    [ "$name" = "$want" ] || continue
    val="${line#*=}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    if [ "${#val}" -ge 2 ]; then
      case "${val%"${val#?}"}" in
        \'|\")
          if [ "${val%"${val#?}"}" = "${val#"${val%?}"}" ]; then
            val="${val#?}"
            val="${val%?}"
          fi
          ;;
      esac
    fi
    [ -n "$val" ] && return 0
  done < "$file"
  return 1
}

checkout_roots() {
  local start="$1" toplevel common
  if toplevel="$(git -C "$start" rev-parse --show-toplevel 2>/dev/null)"; then
    common="$(git -C "$start" rev-parse --git-common-dir 2>/dev/null)"
    case "$common" in
      /*) ;;
      *) common="$toplevel/$common" ;;
    esac
    printf '%s\n' "$(cd "$(dirname "$common")" && pwd)"
    printf '%s\n' "$toplevel"
  else
    printf '%s\n' "$(cd "$start" && pwd)"
  fi
}

lookup() {
  local name file source root
  for name in "$@"; do
    eval "val=\${$name-}"
    if [ -n "${val:-}" ]; then
      printf '%s\t%s\n' "$name" "environment"
      return 0
    fi
  done
  unset val
  local seen=""
  while IFS= read -r root || [ -n "$root" ]; do
    [ -n "$root" ] || continue
    for source in .env .env.local; do
      file="$root/$source"
      case " $seen " in
        *" $file "*) continue ;;
      esac
      seen="$seen $file"
      for name in "$@"; do
        if dotenv_has "$file" "$name"; then
          printf '%s\t%s\n' "$name" "$source"
          return 0
        fi
      done
    done
  done <<EOF
$(checkout_roots "$START" | awk 'NF && !seen[$0]++')
EOF
  return 1
}

GH_HIT="$(lookup GH_TOKEN || true)"

{
  echo '{'
  printf '  "githubToken": '
  if [ -z "$GH_HIT" ]; then
    printf '{"ok": false}'
  else
    name="${GH_HIT%%	*}"
    source="${GH_HIT#*	}"
    printf '{"ok": true, "name": "%s", "source": "%s"}' "$name" "$source"
  fi
  echo
  echo '}'
}

[ -n "$GH_HIT" ] && exit 0
exit 1
