#!/bin/bash
# Inspect a running story-loop Task agent and decide whether to keep waiting,
# look closer, or stop a hung run. Prints one JSON object on stdout.
#
# Usage:
#   watch-agent.sh --workdir <dir> --run-dir <spin-dir> [options]
# Pass the spin directory from the driver JSON so watch-state.json stays
# with that Task spin and does not replace another agent's watch state.
#
# Options:
#   --role SWE|QE|PR|CI|LEARN|CLOSEOUT
#   --agent-id <id>
#   --transcript <path>
#   --terminals-dir <dir>
#   --started-at <epoch>
#   --stall-timeout <seconds>
#   --command-timeout <seconds>
#   --ci-timeout <seconds>
#   --reset                 forget earlier watch state
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib.sh"

storyloop_refuse_xtrace
storyloop_need_python

WORKDIR=""
RUN_DIR=""
ROLE="SWE"
AGENT_ID=""
TRANSCRIPT=""
TERMINALS_DIR=""
STARTED_AT=""
STALL_TIMEOUT=180
COMMAND_TIMEOUT=600
CI_TIMEOUT=1800
RESET=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --workdir) WORKDIR="${2:-}"; shift 2 ;;
    --run-dir) RUN_DIR="${2:-}"; shift 2 ;;
    --role) ROLE="${2:-}"; shift 2 ;;
    --agent-id) AGENT_ID="${2:-}"; shift 2 ;;
    --transcript) TRANSCRIPT="${2:-}"; shift 2 ;;
    --terminals-dir) TERMINALS_DIR="${2:-}"; shift 2 ;;
    --started-at) STARTED_AT="${2:-}"; shift 2 ;;
    --stall-timeout) STALL_TIMEOUT="${2:-}"; shift 2 ;;
    --command-timeout) COMMAND_TIMEOUT="${2:-}"; shift 2 ;;
    --ci-timeout) CI_TIMEOUT="${2:-}"; shift 2 ;;
    --reset) RESET=1; shift ;;
    -h|--help)
      sed -n '2,16p' "$0"
      exit 0
      ;;
    *) storyloop_die "unknown option $1" ;;
  esac
done

[ -n "$WORKDIR" ] || storyloop_die "--workdir is required"
[ -n "$RUN_DIR" ] || storyloop_die "--run-dir is required"
[ -d "$WORKDIR" ] || storyloop_die "workdir does not exist: $WORKDIR"
mkdir -p "$RUN_DIR"

case "$STALL_TIMEOUT" in ''|*[!0-9]*) storyloop_die "--stall-timeout must be a number of seconds" ;; esac
case "$COMMAND_TIMEOUT" in ''|*[!0-9]*) storyloop_die "--command-timeout must be a number of seconds" ;; esac
case "$CI_TIMEOUT" in ''|*[!0-9]*) storyloop_die "--ci-timeout must be a number of seconds" ;; esac
if [ -n "$STARTED_AT" ]; then
  case "$STARTED_AT" in ''|*[!0-9]*) storyloop_die "--started-at must be a unix epoch" ;; esac
fi

STATE_PATH="$RUN_DIR/watch-state.json"
if [ "$RESET" = 1 ]; then
  rm -f "$STATE_PATH"
fi

python3 - "$WORKDIR" "$RUN_DIR" "$ROLE" "$AGENT_ID" "$TRANSCRIPT" "$TERMINALS_DIR" \
  "$STARTED_AT" "$STALL_TIMEOUT" "$COMMAND_TIMEOUT" "$CI_TIMEOUT" "$STATE_PATH" <<'PY'
import hashlib, json, os, re, subprocess, sys, time
from pathlib import Path

(
    workdir, run_dir, role, agent_id, transcript, terminals_dir,
    started_at, stall_timeout, command_timeout, ci_timeout, state_path,
) = sys.argv[1:12]
workdir = os.path.realpath(workdir)
run_dir = os.path.realpath(run_dir)
stall_timeout = int(stall_timeout)
command_timeout = int(command_timeout)
ci_timeout = int(ci_timeout)
now = int(time.time())
started_at = int(started_at) if started_at else now

IGNORE_CMD = re.compile(
    r"(watch-agent\.sh|stop-hung\.sh|run-story-loop\.sh|Cursor|Electron|"
    r"tsserver|typescript-language-server|eslint_d|watchman|Cursor Helper)",
    re.I,
)
SELF_PID = os.getpid()
PARENT_PID = os.getppid()
WORK_CMD = re.compile(
    r"\b(node|npm|npx|pnpm|yarn|bun|python|python3|pytest|vitest|jest|"
    r"playwright|cargo|go|make|mvn|gradle|ruby|bundle|php|composer|"
    r"dotnet|swift|xcodebuild|gh|sleep|curl|wget)\b",
    re.I,
)
CI_WAIT_CMD = re.compile(r"\b(gh|sleep)\b", re.I)
RETRY_HINT = re.compile(r"(retry|again|once more|still failing|hung|timeout)", re.I)


def load_state():
    path = Path(state_path)
    if not path.is_file():
        return {}
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return {}


def save_state(state):
    Path(state_path).write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")


def file_sig(path):
    try:
        st = os.stat(path)
    except OSError:
        return (0, 0)
    return (int(st.st_mtime), int(st.st_size))


def read_tail(path, limit=4000):
    try:
        data = Path(path).read_bytes()
    except OSError:
        return ""
    text = data[-limit:].decode("utf-8", "replace")
    return text


def parse_etime(etime):
    etime = etime.strip()
    days = 0
    if "-" in etime:
        day_s, etime = etime.split("-", 1)
        days = int(day_s)
    parts = [int(p) for p in etime.split(":")]
    if len(parts) == 3:
        hours, minutes, seconds = parts
    elif len(parts) == 2:
        hours, minutes, seconds = 0, parts[0], parts[1]
    else:
        hours, minutes, seconds = 0, 0, parts[0]
    return days * 86400 + hours * 3600 + minutes * 60 + seconds


def list_processes():
    try:
        out = subprocess.check_output(
            ["ps", "-axo", "pid=,ppid=,etime=,pcpu=,stat=,command="],
            stderr=subprocess.DEVNULL,
        ).decode("utf-8", "replace")
    except (OSError, subprocess.CalledProcessError):
        return []
    rows = []
    for line in out.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 5)
        if len(parts) < 6:
            continue
        pid, ppid, etime, pcpu, stat, command = parts
        try:
            rows.append({
                "pid": int(pid),
                "ppid": int(ppid),
                "elapsedSeconds": parse_etime(etime),
                "cpu": float(pcpu),
                "stat": stat,
                "command": command,
            })
        except ValueError:
            continue
    return rows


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


def parse_terminals():
    running = []
    total_bytes = 0
    last_command = ""
    last_output = ""
    if not terminals_dir or not os.path.isdir(terminals_dir):
        return running, total_bytes, last_command, last_output
    for name in sorted(os.listdir(terminals_dir)):
        if not name.endswith(".txt"):
            continue
        path = os.path.join(terminals_dir, name)
        try:
            text = Path(path).read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        total_bytes += len(text.encode("utf-8", "replace"))
        header, _, body = text.partition("\n---\n")
        meta = {}
        for line in header.splitlines():
            if ":" in line:
                key, val = line.split(":", 1)
                meta[key.strip()] = val.strip()
        cwd = meta.get("cwd", "")
        if cwd and not under_workdir(cwd) and os.path.realpath(cwd) != workdir:
            # Keep terminals whose command mentions the workdir.
            if workdir not in text:
                continue
        finished = "last_exit_code" in meta or "exit_code:" in text[-400:]
        command = meta.get("last_command") or meta.get("command") or ""
        pid = meta.get("pid")
        if command:
            last_command = command
        snippet = body.strip()[-1500:]
        if snippet:
            last_output = snippet
        if finished:
            continue
        try:
            pid_n = int(pid) if pid else 0
        except ValueError:
            pid_n = 0
        running.append({
            "file": path,
            "pid": pid_n,
            "cwd": cwd,
            "command": command,
            "outputTail": snippet,
        })
    return running, total_bytes, last_command, last_output


def workdir_fingerprint():
    h = hashlib.sha256()
    newest = 0
    paths = []
    try:
        status = subprocess.check_output(
            ["git", "-C", workdir, "status", "--porcelain"],
            stderr=subprocess.DEVNULL,
        )
        h.update(status)
        diff = subprocess.check_output(
            ["git", "-C", workdir, "diff", "HEAD"],
            stderr=subprocess.DEVNULL,
        )
        h.update(diff)
        for line in status.decode("utf-8", "replace").splitlines():
            rel = line[3:].strip()
            if " -> " in rel:
                rel = rel.split(" -> ", 1)[1]
            if rel:
                paths.append(os.path.join(workdir, rel))
    except (OSError, subprocess.CalledProcessError):
        h.update(b"<no-git>")
    for path in paths:
        try:
            st = os.stat(path)
        except OSError:
            continue
        newest = max(newest, int(st.st_mtime))
        h.update(str(int(st.st_mtime)).encode())
        h.update(str(int(st.st_size)).encode())
    return h.hexdigest(), newest


def find_transcript():
    if transcript and os.path.isfile(transcript):
        return transcript
    if not agent_id:
        return ""
    home = Path.home() / ".cursor" / "projects"
    if not home.is_dir():
        return ""
    matches = list(home.glob(f"**/subagents/{agent_id}.jsonl"))
    matches += list(home.glob(f"**/{agent_id}.jsonl"))
    if not matches:
        return ""
    matches.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    return str(matches[0])


def transcript_retry_loop(path):
    if not path or not os.path.isfile(path):
        return False, ""
    try:
        lines = Path(path).read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return False, ""
    commands = []
    for line in lines[-80:]:
        if '"name":"Shell"' not in line and '"name": "Shell"' not in line:
            continue
        match = re.search(r'"command"\s*:\s*"((?:\\.|[^"\\])*)"', line)
        if match:
            commands.append(bytes(match.group(1), "utf-8").decode("unicode_escape"))
    if len(commands) < 3:
        return False, ""
    last = commands[-1]
    repeats = sum(1 for c in commands[-6:] if c == last)
    if repeats >= 3:
        return True, last
    return False, last


state = load_state()
transcript_path = find_transcript()
t_mtime, t_size = file_sig(transcript_path) if transcript_path else (0, 0)
running_terms, terminal_bytes, last_command, last_output = parse_terminals()
fingerprint, newest_mtime = workdir_fingerprint()
retry_loop, retry_command = transcript_retry_loop(transcript_path)
if retry_command and not last_command:
    last_command = retry_command

processes = []
for proc in list_processes():
    command = proc["command"]
    if proc["pid"] in (SELF_PID, PARENT_PID):
        continue
    if IGNORE_CMD.search(command) or run_dir in command:
        continue
    looks_like_work = bool(WORK_CMD.search(command) or workdir in command)
    if not looks_like_work:
        continue
    cwd = process_cwd(proc["pid"])
    in_tree = under_workdir(cwd) or workdir in command
    if not in_tree:
        continue
    proc["cwd"] = cwd
    processes.append(proc)

# Terminal pids that are still alive count even if lsof missed cwd.
alive = {p["pid"] for p in processes}
for term in running_terms:
    pid = term.get("pid") or 0
    if pid and pid not in alive:
        for proc in list_processes():
            if proc["pid"] == pid and not IGNORE_CMD.search(proc["command"]):
                proc["cwd"] = term.get("cwd") or process_cwd(pid)
                processes.append(proc)
                alive.add(pid)
                if term.get("command"):
                    last_command = term["command"]
                if term.get("outputTail"):
                    last_output = term["outputTail"]

progressed = False
if state:
    if t_size > int(state.get("transcriptSize") or 0):
        progressed = True
    if terminal_bytes > int(state.get("terminalBytes") or 0):
        progressed = True
    if fingerprint != state.get("workdirFingerprint"):
        progressed = True
    old_pids = set(state.get("pids") or [])
    new_pids = {p["pid"] for p in processes}
    if new_pids != old_pids:
        progressed = True
else:
    progressed = True

last_progress = int(state.get("lastProgressAt") or started_at)
if progressed:
    last_progress = now
idle = max(0, now - last_progress)
elapsed = max(0, now - int(state.get("startedAt") or started_at))

long_commands = []
for proc in processes:
    if proc["elapsedSeconds"] < command_timeout:
        continue
    if role in ("CI", "CLOSEOUT") and CI_WAIT_CMD.search(proc["command"]) and proc["elapsedSeconds"] < ci_timeout:
        continue
    long_commands.append(proc)

ci_waiting = (
    role in ("CI", "CLOSEOUT")
    and elapsed < ci_timeout
    and (
        any(CI_WAIT_CMD.search(p["command"]) for p in processes)
        or any(CI_WAIT_CMD.search(t.get("command") or "") for t in running_terms)
        or idle < stall_timeout
    )
)

decision = "wait"
status = "progressing" if progressed else "waiting"
reason = "the agent is still making progress" if progressed else "no new output yet; still inside the stall window"

if retry_loop and idle >= min(60, stall_timeout):
    decision = "stop"
    status = "retry-loop"
    reason = f"the same command was retried without a lasting fix: {retry_command or last_command}"
elif long_commands and idle >= min(stall_timeout, 90):
    decision = "stop"
    status = "command-hung"
    hung = long_commands[0]
    reason = (
        f"command still running after {hung['elapsedSeconds']}s with no recent progress: "
        f"{hung['command'][:200]}"
    )
    last_command = hung["command"]
elif idle >= stall_timeout and not ci_waiting:
    if processes or running_terms:
        decision = "stop"
        status = "stalled"
        reason = (
            f"no transcript, terminal, or worktree progress for {idle}s while a command is still running"
        )
    elif idle >= stall_timeout * 2:
        decision = "inspect"
        status = "quiet"
        reason = (
            f"no progress for {idle}s and no workdir process is visible; inspect the subagent transcript"
        )
    else:
        decision = "inspect"
        status = "quiet"
        reason = f"no progress for {idle}s; inspect the subagent before waiting longer"
elif not progressed and idle >= max(30, stall_timeout // 2):
    decision = "inspect"
    status = "waiting"
    reason = f"no progress for {idle}s; check whether the current command is stuck"

if ci_waiting and decision == "stop" and status != "retry-loop":
    decision = "wait"
    status = "ci-waiting"
    reason = "CI or CLOSEOUT is still waiting on GitHub inside the merge timeout"

save_state({
    "startedAt": int(state.get("startedAt") or started_at),
    "lastCheckAt": now,
    "lastProgressAt": last_progress,
    "transcriptPath": transcript_path,
    "transcriptSize": t_size,
    "transcriptMtime": t_mtime,
    "terminalBytes": terminal_bytes,
    "workdirFingerprint": fingerprint,
    "newestWorkdirMtime": newest_mtime,
    "pids": [p["pid"] for p in processes],
    "lastCommand": last_command,
    "role": role,
    "agentId": agent_id,
})

report = {
    "status": status,
    "decision": decision,
    "reason": reason,
    "role": role,
    "agentId": agent_id or None,
    "elapsedSeconds": elapsed,
    "idleSeconds": idle,
    "progressed": progressed,
    "lastCommand": last_command or None,
    "lastOutput": last_output[-1500:] if last_output else None,
    "transcript": transcript_path or None,
    "processes": [
        {
            "pid": p["pid"],
            "elapsedSeconds": p["elapsedSeconds"],
            "cpu": p["cpu"],
            "command": p["command"][:300],
            "cwd": p.get("cwd") or None,
        }
        for p in processes
    ],
    "runningTerminals": [
        {"pid": t.get("pid"), "command": t.get("command"), "file": t.get("file")}
        for t in running_terms
    ],
}
json.dump(report, sys.stdout, indent=2)
sys.stdout.write("\n")
print(
    f"[Watch] decision={decision} status={status} idle={idle}s elapsed={elapsed}s {reason}",
    file=sys.stderr,
)
PY
