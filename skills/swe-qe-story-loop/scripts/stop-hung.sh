#!/bin/bash
# Stop hung workdir processes from a story-loop Task agent.
# Kills only matching PIDs and their children. Never kills Cursor.
#
# Usage:
#   stop-hung.sh --workdir <dir> [--run-dir <dir>] [--terminals-dir <dir>]
#                [--pid <n>]... [--dry-run]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib.sh"

storyloop_refuse_xtrace
storyloop_need_python

WORKDIR=""
RUN_DIR=""
TERMINALS_DIR=""
DRY_RUN=0
PIDS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --workdir) WORKDIR="${2:-}"; shift 2 ;;
    --run-dir) RUN_DIR="${2:-}"; shift 2 ;;
    --terminals-dir) TERMINALS_DIR="${2:-}"; shift 2 ;;
    --pid) PIDS+=("${2:-}"); shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help)
      sed -n '2,8p' "$0"
      exit 0
      ;;
    *) storyloop_die "unknown option $1" ;;
  esac
done

[ -n "$WORKDIR" ] || storyloop_die "--workdir is required"
[ -d "$WORKDIR" ] || storyloop_die "workdir does not exist: $WORKDIR"

python3 - "$WORKDIR" "$RUN_DIR" "$TERMINALS_DIR" "$DRY_RUN" "${PIDS[@]+"${PIDS[@]}"}" <<'PY'
import json, os, signal, subprocess, sys, time
from pathlib import Path

workdir, run_dir, terminals_dir, dry_run = sys.argv[1:5]
extra_pids = [int(p) for p in sys.argv[5:] if p.isdigit()]
workdir = os.path.realpath(workdir)
dry_run = dry_run == "1"
self_pid = os.getpid()
parent_pid = os.getppid()

IGNORE = (
    "watch-agent.sh", "stop-hung.sh", "run-story-loop.sh",
    "Cursor", "Electron", "tsserver", "typescript-language-server",
)


def process_cwd(pid):
    try:
        out = subprocess.check_output(
            ["lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"],
            stderr=subprocess.DEVNULL,
        ).decode("utf-8", "replace")
    except (OSError, subprocess.CalledProcessError):
        return ""
    for line in out.splitlines():
        if line.startswith("n"):
            return os.path.realpath(line[1:])
    return ""


def under_workdir(path):
    if not path:
        return False
    path = os.path.realpath(path)
    return path == workdir or path.startswith(workdir + os.sep)


def command_of(pid):
    try:
        out = subprocess.check_output(
            ["ps", "-p", str(pid), "-o", "command="],
            stderr=subprocess.DEVNULL,
        ).decode("utf-8", "replace").strip()
    except (OSError, subprocess.CalledProcessError):
        return ""
    return out


def children_of(pid):
    try:
        out = subprocess.check_output(
            ["pgrep", "-P", str(pid)],
            stderr=subprocess.DEVNULL,
        ).decode("utf-8", "replace")
    except (OSError, subprocess.CalledProcessError):
        return []
    kids = []
    for line in out.split():
        try:
            kids.append(int(line))
        except ValueError:
            continue
    return kids


def descendants(pid):
    found = []
    stack = [pid]
    seen = set()
    while stack:
        cur = stack.pop()
        if cur in seen:
            continue
        seen.add(cur)
        found.append(cur)
        stack.extend(children_of(cur))
    return found


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def collect_from_watch_state():
    pids = []
    if not run_dir:
        return pids
    path = Path(run_dir) / "watch-state.json"
    if not path.is_file():
        return pids
    try:
        state = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return pids
    for pid in state.get("pids") or []:
        try:
            pids.append(int(pid))
        except (TypeError, ValueError):
            continue
    return pids


def collect_from_terminals():
    pids = []
    if not terminals_dir or not os.path.isdir(terminals_dir):
        return pids
    for name in os.listdir(terminals_dir):
        if not name.endswith(".txt"):
            continue
        path = os.path.join(terminals_dir, name)
        try:
            text = Path(path).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        header = text.split("\n---\n", 1)[0]
        meta = {}
        for line in header.splitlines():
            if ":" in line:
                key, val = line.split(":", 1)
                meta[key.strip()] = val.strip()
        if "last_exit_code" in meta:
            continue
        cwd = meta.get("cwd", "")
        if cwd and not under_workdir(cwd) and workdir not in text:
            continue
        pid = meta.get("pid")
        if pid and pid.isdigit():
            pids.append(int(pid))
    return pids


candidates = []
for pid in extra_pids + collect_from_watch_state() + collect_from_terminals():
    if pid not in candidates:
        candidates.append(pid)

targets = []
for pid in candidates:
    if pid in (0, 1, self_pid, parent_pid):
        continue
    if not alive(pid):
        continue
    cmd = command_of(pid)
    if any(token.lower() in cmd.lower() for token in IGNORE):
        continue
    cwd = process_cwd(pid)
    if cwd and not under_workdir(cwd) and workdir not in cmd:
        continue
    for child in descendants(pid):
        if child not in targets and child not in (0, 1, self_pid, parent_pid):
            targets.append(child)

killed = []
skipped = []
for pid in targets:
    cmd = command_of(pid)
    if any(token.lower() in cmd.lower() for token in IGNORE):
        skipped.append({"pid": pid, "command": cmd, "reason": "protected"})
        continue
    if dry_run:
        killed.append({"pid": pid, "command": cmd, "signal": "dry-run"})
        continue
    try:
        os.kill(pid, signal.SIGTERM)
        killed.append({"pid": pid, "command": cmd, "signal": "SIGTERM"})
    except OSError as exc:
        skipped.append({"pid": pid, "command": cmd, "reason": str(exc)})

if not dry_run and killed:
    time.sleep(1)
    for item in killed:
        pid = item["pid"]
        if alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
                item["signal"] = "SIGKILL"
            except OSError:
                pass

report = {
    "workdir": workdir,
    "dryRun": dry_run,
    "stopped": killed,
    "skipped": skipped,
}
json.dump(report, sys.stdout, indent=2)
sys.stdout.write("\n")
print(
    f"[Stop] {'would stop' if dry_run else 'stopped'} {len(killed)} process(es)",
    file=sys.stderr,
)
PY
