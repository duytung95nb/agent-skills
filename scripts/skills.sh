#!/bin/bash
# Install, update, inspect, and remove the skills in this repository for
# Cursor, Claude Code, or any skills directory.
#
# Run `scripts/skills.sh --help` for usage.
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SRC="$REPO/skills"
MARKER=".agent-skills-install"

# Status goes to stderr; tables from list/status go to stdout.
log() { echo "$*" >&2; }
die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: scripts/skills.sh <command> [skill ...] [options]

Commands:
  list                 Show the skills in this repo and where each is installed
  install              Install the named skills (or --all)
  update               git pull this repo, then refresh every skill installed from it
  status               Show installed skills and whether each copy is current
  uninstall            Remove skills that this repo installed (never foreign ones)

Options:
  -t, --target <t>     Where to install. Repeatable. One of:
                         cursor   ~/.cursor/skills            (default for install)
                         claude   ~/.claude/skills
                         agents   ~/.agents/skills
                         project  ./.cursor/skills            (current directory)
                         <path>   any directory (must start with /, ./, ../ or ~)
                       update, status, and uninstall default to cursor, claude, and agents.
  -a, --all            Apply to every skill in the repo
      --copy           Copy files (default). Re-run `update` to refresh them
      --link           Symlink to this checkout instead. `git pull` alone updates it
  -f, --force          install: back up and replace a skill this repo did not install
      --no-pull        update: skip `git pull`
  -n, --dry-run        Print what would change; change nothing
  -h, --help

Examples:
  scripts/skills.sh list
  scripts/skills.sh install deploy-to-vercel swe-qe-story-loop
  scripts/skills.sh install --all --target cursor --target claude
  scripts/skills.sh install --all --link
  scripts/skills.sh update
  scripts/skills.sh status
  scripts/skills.sh uninstall swe-qe-story-loop --target cursor

Installed copies carry a .agent-skills-install marker. Only skills with that
marker, or symlinks into this checkout, are ever updated or removed.
EOF
}

# --- argument parsing -------------------------------------------------------

CMD="${1:-}"
case "$CMD" in
  -h|--help) usage; exit 0 ;;
  -*) die "expected a command first, got: $CMD (see --help)" ;;
  "") ;;
  *) shift ;;
esac

TARGETS=()
NAMES=()
ALL=0
MODE=copy
FORCE=0
PULL=1
DRY=0

while [ $# -gt 0 ]; do
  case "$1" in
    -t|--target)
      [ $# -ge 2 ] || die "$1 needs a value"
      TARGETS+=("$2"); shift 2 ;;
    --target=*) TARGETS+=("${1#*=}"); shift ;;
    -a|--all) ALL=1; shift ;;
    --copy) MODE=copy; shift ;;
    --link) MODE=link; shift ;;
    -f|--force) FORCE=1; shift ;;
    --no-pull) PULL=0; shift ;;
    -n|--dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *) NAMES+=("$1"); shift ;;
  esac
done

# --- helpers ----------------------------------------------------------------

run() {
  if [ "$DRY" = 1 ]; then log "[dry-run] $*"; else "$@"; fi
}

valid_name() {
  case "$1" in
    ""|[!a-z0-9]*|*[!a-z0-9-]*) return 1 ;;
    *) return 0 ;;
  esac
}

repo_skills() {
  local d
  for d in "$SRC"/*/; do
    [ -f "${d}SKILL.md" ] || continue
    basename "$d"
  done
}

skill_exists() { [ -f "$SRC/$1/SKILL.md" ]; }

skill_desc() {
  awk '
    NR==1 && $0!="---" {exit}
    NR>1 && $0=="---" {exit}
    /^description:/ {
      sub(/^description:[ \t]*/, "")
      if ($0 ~ /^[>|][-+]?$/ || $0 == "") { getline; sub(/^[ \t]+/, "") }
      print; exit
    }
  ' "$SRC/$1/SKILL.md" | cut -c1-90
}

# Sets TD (a directory) from a target keyword or path. Returns 1 if unknown.
TD=""
target_dir() {
  case "$1" in
    cursor)  TD="$HOME/.cursor/skills" ;;
    claude)  TD="$HOME/.claude/skills" ;;
    agents)  TD="$HOME/.agents/skills" ;;
    project) TD="$PWD/.cursor/skills" ;;
    "~"|"~/"*) TD="$HOME${1#\~}" ;;
    /*)      TD="$1" ;;
    ./*|../*) TD="$PWD/$1" ;;
    *) echo "error: unknown target '$1' (cursor, claude, agents, project, or a path starting with /, ./, ../ or ~)" >&2
       return 1 ;;
  esac
}

# Fills RESOLVED with target directories. $1 is "all" or "cursor" (the default set).
RESOLVED=()
resolve_targets() {
  local default="$1" t
  RESOLVED=()
  if [ ${#TARGETS[@]} -gt 0 ]; then
    for t in "${TARGETS[@]}"; do
      target_dir "$t" || exit 1
      RESOLVED+=("$TD")
    done
  elif [ "$default" = all ]; then
    RESOLVED=("$HOME/.cursor/skills" "$HOME/.claude/skills" "$HOME/.agents/skills")
  else
    RESOLVED=("$HOME/.cursor/skills")
  fi
}

# absent | linked | copy | foreign
state_of() {
  local p="$1/$2"
  if [ -L "$p" ]; then
    if [ "$(readlink "$p")" = "$SRC/$2" ]; then echo linked; else echo foreign; fi
  elif [ -d "$p" ]; then
    if [ -f "$p/$MARKER" ] && grep -qx "source=$REPO" "$p/$MARKER"; then echo copy; else echo foreign; fi
  elif [ -e "$p" ]; then
    echo foreign
  else
    echo absent
  fi
}

marker_val() { sed -n "s/^$2=//p" "$1/$MARKER" 2>/dev/null | head -1; }

# Checksum of dependency manifests, so a changed lockfile can invalidate installed node_modules.
deps_hash() {
  (cd "$SRC/$1" && find . -name node_modules -prune -o \( -name package.json -o -name package-lock.json \) -type f -print \
    | sort | while read -r f; do cat "$f"; done | cksum | cut -d' ' -f1)
}

write_marker() {
  [ "$DRY" = 1 ] && return 0
  local commit
  commit="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)"
  printf 'source=%s\ncommit=%s\ninstalled=%s\ndeps=%s\n' \
    "$REPO" "$commit" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(deps_hash "$2")" > "$1/$2/$MARKER"
}

# Remove one skill directory or symlink. Refuses anything that is not <dir>/<valid-name>.
safe_remove() {
  local p="$1" base parent
  base="$(basename "$p")"
  parent="$(dirname "$p")"
  valid_name "$base" || die "refusing to remove $p"
  [ "$parent" != "/" ] && [ "$parent" != "$HOME" ] || die "refusing to remove $p"
  run rm -rf "$p"
}

sync_copy() {
  command -v rsync >/dev/null 2>&1 || die "rsync is required for --copy installs; use --link or install rsync"
  run mkdir -p "$2/$1"
  run rsync -a --delete --exclude node_modules --exclude .DS_Store --exclude "$MARKER" "$SRC/$1/" "$2/$1/"
}

differs() {
  ! diff -rq -x node_modules -x .DS_Store -x "$MARKER" "$SRC/$1" "$2/$1" >/dev/null 2>&1
}

# Installed node_modules belong to the old manifests; drop them so the skill reinstalls.
purge_stale_deps() {
  local dest="$1/$2" old new
  old="$(marker_val "$dest" deps)"
  new="$(deps_hash "$2")"
  if [ -n "$old" ] && [ "$old" != "$new" ]; then
    local nm
    while IFS= read -r nm; do
      [ -n "$nm" ] && run rm -rf "$nm"
    done < <(find "$dest" -maxdepth 3 -name node_modules -type d -prune 2>/dev/null)
    log "       dependencies changed; removed stale node_modules for $2"
  fi
}

backup_foreign() {
  local bdir ts
  bdir="$(dirname "$1")/.agent-skills-backup/$(basename "$1")"
  ts="$(date +%Y%m%d%H%M%S)"
  run mkdir -p "$bdir"
  run mv "$1/$2" "$bdir/$2-$ts"
  log "backup $2 -> $bdir/$2-$ts"
}

# --- commands ---------------------------------------------------------------

select_names() {
  # Names from the command line, or every repo skill with --all. Validates existence.
  SELECTED=()
  local n
  if [ "$ALL" = 1 ]; then
    while IFS= read -r n; do SELECTED+=("$n"); done < <(repo_skills)
  else
    for n in "${NAMES[@]}"; do
      valid_name "$n" || die "invalid skill name: $n"
      skill_exists "$n" || die "no such skill in this repo: $n (try: scripts/skills.sh list)"
      SELECTED+=("$n")
    done
  fi
}

install_one() {
  local dir="$1" name="$2" st
  st="$(state_of "$dir" "$name")"

  if [ "$st" = foreign ]; then
    if [ "$FORCE" != 1 ]; then
      log "skip   $name ($dir): exists and was not installed from this repo. Use --force to back it up and replace it."
      return 0
    fi
    backup_foreign "$dir" "$name"
    st=absent
  fi

  run mkdir -p "$dir"
  if [ "$MODE" = link ]; then
    [ "$st" = absent ] || safe_remove "$dir/$name"
    run ln -s "$SRC/$name" "$dir/$name"
    log "link   $name -> $dir/$name"
  else
    [ "$st" != linked ] || safe_remove "$dir/$name"
    if [ "$st" = copy ]; then purge_stale_deps "$dir" "$name"; fi
    sync_copy "$name" "$dir"
    write_marker "$dir" "$name"
    log "copy   $name -> $dir/$name"
  fi
}

cmd_install() {
  [ "$ALL" = 1 ] || [ ${#NAMES[@]} -gt 0 ] || die "name the skills to install, or pass --all (see: scripts/skills.sh list)"
  select_names
  resolve_targets cursor
  local dir name
  for dir in "${RESOLVED[@]}"; do
    for name in "${SELECTED[@]}"; do
      install_one "$dir" "$name"
    done
  done
}

pull_repo() {
  [ "$PULL" = 1 ] || return 0
  git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || die "$REPO is not a git checkout; pass --no-pull"
  local before after
  before="$(git -C "$REPO" rev-parse --short HEAD)"
  if [ "$DRY" = 1 ]; then
    log "[dry-run] git -C $REPO pull --ff-only"
    return 0
  fi
  log "pull   $REPO"
  git -C "$REPO" pull --ff-only >&2 || die "git pull failed. Resolve it in $REPO, or pass --no-pull to refresh from the current checkout."
  after="$(git -C "$REPO" rev-parse --short HEAD)"
  if [ "$before" = "$after" ]; then log "       already at $after"; else log "       $before -> $after"; fi
}

update_one() {
  local dir="$1" name="$2" st
  st="$(state_of "$dir" "$name")"
  case "$st" in
    linked)
      log "ok     $name ($dir): linked to this checkout" ;;
    copy)
      if differs "$name" "$dir"; then
        purge_stale_deps "$dir" "$name"
        sync_copy "$name" "$dir"
        write_marker "$dir" "$name"
        log "update $name ($dir)"
      else
        log "ok     $name ($dir): up to date"
      fi ;;
  esac
}

cmd_update() {
  pull_repo
  resolve_targets all
  local dir p name st any=0 installed=" "

  if [ "$ALL" != 1 ] && [ ${#NAMES[@]} -gt 0 ]; then
    for name in "${NAMES[@]}"; do
      valid_name "$name" || die "invalid skill name: $name"
    done
  fi

  for dir in "${RESOLVED[@]}"; do
    [ -d "$dir" ] || continue
    for p in "$dir"/*; do
      [ -e "$p" ] || [ -L "$p" ] || continue
      name="$(basename "$p")"
      valid_name "$name" || continue
      if [ "$ALL" != 1 ] && [ ${#NAMES[@]} -gt 0 ]; then
        case " ${NAMES[*]} " in *" $name "*) ;; *) continue ;; esac
      fi
      st="$(state_of "$dir" "$name")"
      [ "$st" = linked ] || [ "$st" = copy ] || continue
      any=1
      installed="$installed$name "
      if skill_exists "$name"; then
        update_one "$dir" "$name"
      else
        log "gone   $name ($dir): no longer in this repo. Remove it with: scripts/skills.sh uninstall $name"
      fi
    done
  done

  [ "$any" = 1 ] || log "nothing installed from this repo in: ${RESOLVED[*]}"

  local missing="" n
  while IFS= read -r n; do
    case "$installed" in *" $n "*) ;; *) missing="$missing $n" ;; esac
  done < <(repo_skills)
  if [ -n "$missing" ]; then
    log "new    not installed:$missing"
    log "       install with: scripts/skills.sh install <name> (or --all)"
  fi
}

cmd_status() {
  resolve_targets all
  local dir name st detail p any
  echo "repo: $REPO @ $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)"
  for dir in "${RESOLVED[@]}"; do
    echo
    echo "$dir"
    if [ ! -d "$dir" ]; then echo "  (missing)"; continue; fi
    any=0
    while IFS= read -r name; do
      st="$(state_of "$dir" "$name")"
      case "$st" in
        absent) continue ;;
        linked) detail="linked to this checkout" ;;
        copy)
          if differs "$name" "$dir"; then detail="outdated (run update)"; else detail="current"; fi
          detail="$detail, commit $(marker_val "$dir/$name" commit)" ;;
        foreign) detail="not installed from this repo" ;;
      esac
      printf '  %-28s %-8s %s\n' "$name" "$st" "$detail"
      any=1
    done < <(repo_skills)
    for p in "$dir"/*; do
      [ -e "$p" ] || [ -L "$p" ] || continue
      name="$(basename "$p")"
      skill_exists "$name" && continue
      st="$(state_of "$dir" "$name")"
      case "$st" in
        linked|copy) printf '  %-28s %-8s %s\n' "$name" "$st" "removed from this repo"; any=1 ;;
      esac
    done
    [ "$any" = 1 ] || echo "  (nothing from this repo)"
  done
}

cmd_list() {
  resolve_targets all
  local name dir where
  while IFS= read -r name; do
    where=""
    for dir in "${RESOLVED[@]}"; do
      case "$(state_of "$dir" "$name")" in
        linked|copy) where="$where ${dir/#$HOME/~}" ;;
      esac
    done
    printf '%s\n  %s\n' "$name" "$(skill_desc "$name")"
    [ -z "$where" ] || printf '  installed in:%s\n' "$where"
  done < <(repo_skills)
}

cmd_uninstall() {
  [ "$ALL" = 1 ] || [ ${#NAMES[@]} -gt 0 ] || die "name the skills to remove, or pass --all"
  resolve_targets all
  local dir name st
  if [ "$ALL" = 1 ]; then
    SELECTED=()
    while IFS= read -r name; do SELECTED+=("$name"); done < <(repo_skills)
  else
    SELECTED=()
    for name in "${NAMES[@]}"; do
      valid_name "$name" || die "invalid skill name: $name"
      SELECTED+=("$name")
    done
  fi
  for dir in "${RESOLVED[@]}"; do
    for name in "${SELECTED[@]}"; do
      st="$(state_of "$dir" "$name")"
      case "$st" in
        linked|copy) safe_remove "$dir/$name"; log "remove $name ($dir)" ;;
        foreign) log "skip   $name ($dir): not installed from this repo; remove it by hand if you want it gone" ;;
      esac
    done
  done
}

case "$CMD" in
  list) cmd_list ;;
  install) cmd_install ;;
  update) cmd_update ;;
  status) cmd_status ;;
  uninstall) cmd_uninstall ;;
  ""|help) usage ;;
  *) die "unknown command: $CMD (see --help)" ;;
esac
