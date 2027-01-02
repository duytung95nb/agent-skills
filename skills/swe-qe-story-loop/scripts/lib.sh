#!/bin/bash
# Shared helpers for the SWE/QE story loop. Source this file; do not execute it.
# Bash 3.2 compatible. Python 3 is used only to read/write JSON.

storyloop_die() { echo "error: $*" >&2; exit 1; }

storyloop_log() { echo "$*" >&2; }

storyloop_refuse_xtrace() {
  case "$-" in
    *x*) storyloop_die "refusing to run with shell tracing enabled" ;;
  esac
}

storyloop_need_python() {
  command -v python3 >/dev/null 2>&1 || storyloop_die "python3 is required to parse JSON"
}

# ---------------------------------------------------------------------------
# git
# ---------------------------------------------------------------------------

storyloop_git() {
  git -C "$1" "${@:2}"
}

storyloop_repo_root() {
  git -C "$1" rev-parse --show-toplevel
}

storyloop_head_sha() {
  git -C "$1" rev-parse HEAD
}

storyloop_is_clean() {
  # $1 cwd. Lines matching $2 (optional grep -E pattern on the path) are ignored.
  local cwd="$1" ignore="${2:-}" line path
  while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    path="${line#???}"
    if [ -n "$ignore" ] && printf '%s\n' "$path" | grep -E "$ignore" >/dev/null 2>&1; then
      continue
    fi
    return 1
  done <<EOF
$(git -C "$cwd" status --porcelain)
EOF
  return 0
}

storyloop_exclude_locally() {
  local repo="$1" entry="$2"
  local git_dir exclude_file
  git_dir="$(cd "$repo" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if [ -z "$git_dir" ]; then
    git_dir="$(git -C "$repo" rev-parse --git-common-dir)"
    case "$git_dir" in
      /*) ;;
      *) git_dir="$repo/$git_dir" ;;
    esac
  fi
  exclude_file="$git_dir/info/exclude"
  mkdir -p "$(dirname "$exclude_file")"
  if [ -f "$exclude_file" ] && grep -Fxq "$entry" "$exclude_file"; then
    return 0
  fi
  printf '%s\n' "$entry" >> "$exclude_file"
}

storyloop_branch_exists() {
  git -C "$1" rev-parse --verify --quiet "refs/heads/$2" >/dev/null 2>&1
}

storyloop_create_worktree() {
  local repo="$1" worktree="$2" branch="$3"
  [ -e "$worktree" ] && return 0
  mkdir -p "$(dirname "$worktree")"
  if storyloop_branch_exists "$repo" "$branch"; then
    git -C "$repo" worktree add "$worktree" "$branch"
  else
    git -C "$repo" worktree add -b "$branch" "$worktree" HEAD
  fi
}

storyloop_main_checkout() {
  local start="$1" toplevel common
  toplevel="$(git -C "$start" rev-parse --show-toplevel 2>/dev/null || true)"
  [ -n "$toplevel" ] || { printf '%s\n' "$start"; return; }
  if [ -d "$toplevel/.git" ]; then
    printf '%s\n' "$toplevel"
    return
  fi
  common="$(git -C "$start" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if [ -z "$common" ]; then
    common="$(git -C "$start" rev-parse --git-common-dir)"
    case "$common" in
      /*) ;;
      *) common="$toplevel/$common" ;;
    esac
  fi
  printf '%s\n' "$(dirname "$common")"
}

storyloop_default_branch() {
  local repo="$1" ref current
  ref="$(git -C "$repo" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -n "$ref" ]; then
    printf '%s\n' "${ref#refs/remotes/origin/}"
    return 0
  fi
  if git -C "$repo" rev-parse --verify --quiet origin/main >/dev/null; then
    printf 'main\n'
    return 0
  fi
  if git -C "$repo" rev-parse --verify --quiet origin/master >/dev/null; then
    printf 'master\n'
    return 0
  fi
  current="$(git -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [ -n "$current" ] && [ "$current" != "HEAD" ]; then
    printf '%s\n' "$current"
    return 0
  fi
  if git -C "$repo" rev-parse --verify --quiet main >/dev/null; then
    printf 'main\n'
    return 0
  fi
  if git -C "$repo" rev-parse --verify --quiet master >/dev/null; then
    printf 'master\n'
    return 0
  fi
  return 1
}

storyloop_default_start_ref() {
  local repo="$1" branch="$2"
  if git -C "$repo" rev-parse --verify --quiet "origin/$branch" >/dev/null; then
    printf 'origin/%s\n' "$branch"
    return 0
  fi
  if git -C "$repo" rev-parse --verify --quiet "$branch" >/dev/null; then
    printf '%s\n' "$branch"
    return 0
  fi
  return 1
}

storyloop_create_learn_worktree() {
  local repo="$1" worktree="$2" branch="$3" start_ref="$4"
  [ -e "$worktree" ] && return 0
  mkdir -p "$(dirname "$worktree")"
  if storyloop_branch_exists "$repo" "$branch"; then
    git -C "$repo" worktree add "$worktree" "$branch"
  else
    git -C "$repo" worktree add -b "$branch" "$worktree" "$start_ref"
  fi
}

storyloop_commit_all() {
  local cwd="$1" message="$2"
  git -C "$cwd" add -A
  if [ -z "$(git -C "$cwd" status --porcelain)" ]; then
    return 1
  fi
  git -C "$cwd" commit -m "$message"
  return 0
}

storyloop_commit_crew() {
  local cwd="$1" message="$2"
  [ -d "$cwd/.story-loop.crew" ] || return 1
  git -C "$cwd" add -- .story-loop.crew
  if git -C "$cwd" diff --cached --quiet -- .story-loop.crew; then
    return 1
  fi
  git -C "$cwd" commit -m "$message"
  return 0
}

storyloop_fingerprint() {
  # $1 cwd. Prints "tracked_hash untracked_hash"
  local cwd="$1"
  storyloop_need_python
  python3 - "$cwd" <<'PY'
import hashlib, os, subprocess, sys
cwd = sys.argv[1]

def git(*args):
    return subprocess.check_output(["git", "-C", cwd, *args], stderr=subprocess.DEVNULL)

head = git("rev-parse", "HEAD").decode()
diff = git("diff", "HEAD")
tracked = hashlib.sha256(head.encode() + diff).hexdigest()
raw = git("ls-files", "-o", "--exclude-standard", "-z")
paths = sorted(p for p in raw.decode("utf-8", "replace").split("\0") if p)
h = hashlib.sha256()
for rel in paths:
    h.update(rel.encode())
    path = os.path.join(cwd, rel)
    try:
        with open(path, "rb") as f:
            h.update(f.read())
    except OSError:
        h.update(b"<unreadable>")
print(tracked, h.hexdigest())
PY
}

storyloop_pr_skill_dir() {
  local here="$1"
  local skill candidates=()
  [ -n "${STORY_LOOP_PR_SKILL_DIR:-}" ] && candidates+=("$STORY_LOOP_PR_SKILL_DIR")
  candidates+=("$(cd "$here/../../raise-github-pull-request" 2>/dev/null && pwd)")
  candidates+=("$HOME/.cursor/skills/raise-github-pull-request")
  candidates+=("$HOME/.agents/skills/raise-github-pull-request")
  candidates+=("$HOME/.claude/skills/raise-github-pull-request")
  for skill in "${candidates[@]}"; do
    [ -n "$skill" ] && [ -f "$skill/SKILL.md" ] && { printf '%s\n' "$skill"; return 0; }
  done
  return 1
}

storyloop_closeout_skill_dir() {
  local here="$1"
  local skill candidates=()
  [ -n "${STORY_LOOP_CLOSEOUT_SKILL_DIR:-}" ] && candidates+=("$STORY_LOOP_CLOSEOUT_SKILL_DIR")
  candidates+=("$(cd "$here/../../story-closeout" 2>/dev/null && pwd)")
  candidates+=("$HOME/.cursor/skills/story-closeout")
  candidates+=("$HOME/.agents/skills/story-closeout")
  candidates+=("$HOME/.claude/skills/story-closeout")
  for skill in "${candidates[@]}"; do
    [ -n "$skill" ] && [ -f "$skill/SKILL.md" ] && { printf '%s\n' "$skill"; return 0; }
  done
  return 1
}

# ---------------------------------------------------------------------------
# JSON / config / story / reports (python3)
# ---------------------------------------------------------------------------

storyloop_py() {
  storyloop_need_python
  python3 - "$@" <<'PY'
import json, os, re, sys
from pathlib import Path

DEFAULT_FINALIZE = (
    "Set the story status to Done in {{storyFile}}, and update every other place "
    "that records that status. Do not change scope."
)

SECRET_PATTERNS = [
    ("secret-anthropic", re.compile(r"sk-ant-[A-Za-z0-9_-]{20,}"), "Anthropic-style API key"),
    ("secret-openai", re.compile(r"\bsk-(?!ant-)(?:proj-)?[A-Za-z0-9_-]{32,}"), "OpenAI-style API key"),
    ("secret-cursor", re.compile(r"\bcursor_[A-Za-z0-9]{24,}"), "Cursor API key"),
    ("secret-aws", re.compile(r"\bAKIA[0-9A-Z]{16}\b"), "AWS access key id"),
    ("secret-private-key", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"), "private key block"),
]
SECRET_PATHS = re.compile(r"(^|/)\.env(\.(?!example$).*)?$|\.pem$")
MAX_SCAN_BYTES = 1024 * 1024
EMPTY = {"", "-", "—", "–", "none", "n/a"}

ALLOWED = {
    "storiesDir", "storyIdPattern", "context", "sections", "preflight",
    "verifyCommands", "qeChecks", "sweConstraints", "finalizeInstructions",
    "finalizeChecks", "forbiddenContent", "secretScan", "scrubEnv", "maxRounds",
    "watchInterval", "stallTimeout", "commandTimeout", "maxHangRetries",
}
ALLOWED_SECTIONS = {"acceptance", "prompt", "plan"}
ALLOWED_PREFLIGHT = {
    "statusField", "allowedStatuses", "gateField", "codingField",
    "dependsOnField", "indexFile", "doneStatuses", "knownStatuses",
}
ALLOWED_RULE = {"id", "pattern", "message", "pathPattern", "excludePathPattern"}


def dump(obj):
    json.dump(obj, sys.stdout, indent=2)
    sys.stdout.write("\n")


def load_json_file(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def die(msg):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def parse_config(raw):
    if not isinstance(raw, dict):
        die("config must be a JSON object")
    unknown = set(raw) - ALLOWED
    if unknown:
        die("unknown config fields: " + ", ".join(sorted(unknown)))
    sections_in = raw.get("sections") or {}
    if not isinstance(sections_in, dict):
        die("sections must be an object")
    unknown_s = set(sections_in) - ALLOWED_SECTIONS
    if unknown_s:
        die("unknown sections fields: " + ", ".join(sorted(unknown_s)))
    pre = raw.get("preflight")
    if pre is not None:
        if not isinstance(pre, dict):
            die("preflight must be an object")
        unknown_p = set(pre) - ALLOWED_PREFLIGHT
        if unknown_p:
            die("unknown preflight fields: " + ", ".join(sorted(unknown_p)))
        pre = {
            "statusField": pre.get("statusField", "Status"),
            "allowedStatuses": list(pre.get("allowedStatuses") or []),
            "gateField": pre.get("gateField"),
            "codingField": pre.get("codingField"),
            "dependsOnField": pre.get("dependsOnField"),
            "indexFile": pre.get("indexFile"),
            "doneStatuses": list(pre.get("doneStatuses") or ["Done"]),
            "knownStatuses": list(
                pre.get("knownStatuses")
                or ["Not started", "Ready", "In progress", "Blocked", "Done"]
            ),
        }
    rules = []
    for rule in raw.get("forbiddenContent") or []:
        if not isinstance(rule, dict):
            die("forbiddenContent entries must be objects")
        unknown_r = set(rule) - ALLOWED_RULE
        if unknown_r:
            die("unknown forbiddenContent fields: " + ", ".join(sorted(unknown_r)))
        for req in ("id", "pattern", "message"):
            if req not in rule:
                die(f"forbiddenContent missing {req}")
        rules.append({
            "id": rule["id"],
            "pattern": rule["pattern"],
            "message": rule["message"],
            "pathPattern": rule.get("pathPattern"),
            "excludePathPattern": rule.get("excludePathPattern"),
        })
    max_rounds = raw.get("maxRounds", 3)
    if not isinstance(max_rounds, int) or isinstance(max_rounds, bool) or max_rounds < 1:
        die("maxRounds must be a positive integer")
    def positive_int(name, default):
        value = raw.get(name, default)
        if not isinstance(value, int) or isinstance(value, bool) or value < 1:
            die(f"{name} must be a positive integer")
        return value
    watch_interval = positive_int("watchInterval", 60)
    stall_timeout = positive_int("stallTimeout", 180)
    command_timeout = positive_int("commandTimeout", 600)
    max_hang_retries = positive_int("maxHangRetries", 2)
    secret_scan = raw.get("secretScan", True)
    if not isinstance(secret_scan, bool):
        die("secretScan must be a boolean")
    return {
        "storiesDir": raw.get("storiesDir") or "",
        "storyIdPattern": raw.get("storyIdPattern") or r"[A-Z]{1,6}-\d+",
        "context": list(raw.get("context") or []),
        "sections": {
            "acceptance": sections_in.get("acceptance") or "Done when",
            "prompt": sections_in.get("prompt") or "Coding prompt",
            "plan": sections_in.get("plan") or "Coding plan",
        },
        "preflight": pre,
        "verifyCommands": list(raw.get("verifyCommands") or []),
        "qeChecks": list(raw.get("qeChecks") or []),
        "sweConstraints": list(raw.get("sweConstraints") or []),
        "finalizeInstructions": raw.get("finalizeInstructions") or DEFAULT_FINALIZE,
        "finalizeChecks": list(raw.get("finalizeChecks") or []),
        "forbiddenContent": rules,
        "secretScan": secret_scan,
        "scrubEnv": list(raw.get("scrubEnv") or ["ANTHROPIC_API_KEY", "OPENAI_API_KEY"]),
        "maxRounds": max_rounds,
        "watchInterval": watch_interval,
        "stallTimeout": stall_timeout,
        "commandTimeout": command_timeout,
        "maxHangRetries": max_hang_retries,
    }


def cmd_load_config(path):
    p = Path(path)
    if not p.is_file():
        dump(parse_config({}))
        return
    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        die(f"invalid JSON in {path}: {e}")
    dump(parse_config(raw))


def meta_row(markdown, field):
    for line in markdown.splitlines():
        cells = [c.strip() for c in line.split("|")]
        if len(cells) >= 3 and cells[1].lower() == field.lower():
            return cells[2]
    return None


def section(markdown, heading):
    lines = markdown.splitlines()
    start = None
    pat = re.compile(r"^##\s+" + re.escape(heading) + r"\s*$", re.I)
    for i, line in enumerate(lines):
        if pat.match(line):
            start = i + 1
            break
    if start is None:
        return None
    end = len(lines)
    for i in range(start, len(lines)):
        if re.match(r"^##\s", lines[i]):
            end = i
            break
    return "\n".join(lines[start:end]).strip()


def cmd_resolve_story(repo, arg, config_path):
    cfg = load_json_file(config_path)
    root = Path(repo)
    abs_path = Path(arg)
    if not abs_path.is_absolute():
        abs_path = (root / arg).resolve()
    if not abs_path.is_file():
        stories = cfg.get("storiesDir") or ""
        if not stories:
            die(f'"{arg}" is not a file, and storiesDir is not set in the config to look up ids')
        directory = (root / stories).resolve()
        if not directory.is_dir():
            die(f"storiesDir {directory} does not exist")
        names = [n for n in os.listdir(directory) if n.startswith(f"{arg}-") and n.endswith(".md")]
        if len(names) != 1:
            die(f'expected exactly one story file starting with "{arg}-" in {directory}, found {len(names)}')
        abs_path = directory / names[0]
    base = abs_path.name
    match = re.match("^(" + cfg["storyIdPattern"] + ")", base)
    if not match:
        die(f'cannot derive a story id from "{base}" with pattern {cfg["storyIdPattern"]}')
    rel = abs_path.relative_to(root).as_posix()
    dump({"id": match.group(1), "file": rel, "path": str(abs_path)})


def status_in_index(index, story_id, known):
    for line in index.splitlines():
        if not line.startswith("|") or story_id not in line:
            continue
        cells = [c.strip() for c in line.split("|")]
        if not any(f"[{story_id}]" in c for c in cells):
            continue
        for c in cells:
            if c in known:
                return c
    return None


def cmd_preflight(repo, story_path, config_path):
    cfg = load_json_file(config_path)
    markdown = Path(story_path).read_text(encoding="utf-8")
    problems = []
    acc = cfg["sections"]["acceptance"]
    if not section(markdown, acc):
        problems.append(f'story has no "## {acc}" section, so QE has no checklist')
    pf = cfg.get("preflight")
    if not pf:
        dump({"problems": problems})
        return
    status = meta_row(markdown, pf["statusField"])
    allowed = pf.get("allowedStatuses") or []
    if allowed and (status or "") not in allowed:
        problems.append(f'status is "{status if status is not None else "missing"}"; allowed: {", ".join(allowed)}')
    if pf.get("gateField"):
        gate = meta_row(markdown, pf["gateField"])
        if gate is not None and gate.lower() not in EMPTY:
            problems.append(f'{pf["gateField"]} is "{gate}": stop at the gate instead of inventing its answer')
    if pf.get("codingField"):
        coding = meta_row(markdown, pf["codingField"])
        if coding is not None and re.match(r"^none\b", coding, re.I):
            problems.append(f'{pf["codingField"]} is "{coding}": this story needs no code')
    if pf.get("dependsOnField") and pf.get("indexFile"):
        deps = meta_row(markdown, pf["dependsOnField"]) or ""
        ids = re.findall(cfg["storyIdPattern"], deps)
        index_path = Path(repo) / pf["indexFile"]
        index = index_path.read_text(encoding="utf-8")
        known = pf.get("knownStatuses") or []
        done = pf.get("doneStatuses") or ["Done"]
        for dep in ids:
            st = status_in_index(index, dep, known)
            if not st or st not in done:
                problems.append(
                    f'dependency {dep} is "{st or "not found in index"}", not {"/".join(done)}'
                )
    dump({"problems": problems})


def changed_files(cwd, base_sha):
    def git_z(*args):
        out = subprocess_git(cwd, list(args) + ["-z"])
        return [p for p in out.split("\0") if p]

    tracked = git_z("diff", "--name-only", "--diff-filter=ACMR", base_sha)
    untracked = git_z("ls-files", "-o", "--exclude-standard")
    return sorted(set(tracked) | set(untracked))


def subprocess_git(cwd, args):
    import subprocess
    return subprocess.check_output(["git", "-C", cwd, *args], stderr=subprocess.DEVNULL).decode("utf-8", "replace")


def cmd_static_checks(cwd, base_sha, config_path):
    cfg = load_json_file(config_path)
    files = [f for f in changed_files(cwd, base_sha) if not f.startswith(".story-loop/")]
    defects = []
    n = 0

    def add(**kwargs):
        nonlocal n
        n += 1
        defects.append({"id": f"STATIC-{n}", "source": "static check", **kwargs})

    if not files:
        add(
            severity="blocker",
            observed=f"no changes since {base_sha[:7]}",
            expected="the story's implementation exists in the working tree",
            repro=f"git diff {base_sha[:7]}",
        )
        dump(defects)
        return

    rules = []
    for r in cfg.get("forbiddenContent") or []:
        rules.append({
            **r,
            "re": re.compile(r["pattern"]),
            "include": re.compile(r["pathPattern"]) if r.get("pathPattern") else None,
            "exclude": re.compile(r["excludePathPattern"]) if r.get("excludePathPattern") else None,
        })

    for rel in files:
        if cfg.get("secretScan", True) and SECRET_PATHS.search(rel):
            add(
                severity="blocker",
                file=rel,
                observed="secret-bearing file is part of the change",
                expected="env files and key files stay out of the change",
                repro=f"git status -- {rel}",
            )
        abs_path = Path(cwd) / rel
        try:
            info = abs_path.stat()
        except OSError:
            continue
        if not abs_path.is_file() or info.st_size > MAX_SCAN_BYTES:
            continue
        data = abs_path.read_bytes()
        if b"\0" in data:
            continue
        lines = data.decode("utf-8", "replace").split("\n")
        for i, text in enumerate(lines):
            if cfg.get("secretScan", True):
                for _sid, cre, message in SECRET_PATTERNS:
                    if cre.search(text):
                        add(
                            severity="blocker",
                            file=rel,
                            line=i + 1,
                            observed=f"{message} in changed file",
                            expected="no credentials in the change",
                            repro=f"rg -n {rel}",
                        )
            for r in rules:
                if r["include"] and not r["include"].search(rel):
                    continue
                if r["exclude"] and r["exclude"].search(rel):
                    continue
                if r["re"].search(text):
                    add(
                        severity="blocker",
                        file=rel,
                        line=i + 1,
                        observed=f'rule {r["id"]} matched: {text.strip()[:160]}',
                        expected=r["message"],
                        repro=f'rg -n {rel}',
                    )
    dump(defects)


def extract_json(text):
    fenced = list(re.finditer(r"```(?:json)?\s*\n([\s\S]*?)```", text))
    for m in reversed(fenced):
        body = m.group(1)
        try:
            return json.loads(body)
        except json.JSONDecodeError:
            continue
    start = text.rfind('{"storyId"')
    if start >= 0:
        try:
            return json.loads(text[start:])
        except json.JSONDecodeError:
            pass
    start = text.rfind("{")
    if start >= 0:
        try:
            return json.loads(text[start:])
        except json.JSONDecodeError:
            pass
    raise ValueError("no JSON report found")


def parse_qe(obj):
    if not isinstance(obj, dict):
        raise ValueError("report is not an object")
    for key in ("storyId", "verdict", "criteria", "checksRun", "defects"):
        if key not in obj:
            raise ValueError(f"missing {key}")
    if obj["verdict"] not in ("PASS", "FAIL", "BLOCKED_ON_GATE"):
        raise ValueError("invalid verdict")
    if obj["verdict"] == "BLOCKED_ON_GATE" and not obj.get("gateId"):
        raise ValueError("gateId is required for BLOCKED_ON_GATE")
    criteria = obj["criteria"]
    checks = obj["checksRun"]
    defects = obj["defects"]
    if not isinstance(criteria, list) or not isinstance(checks, list) or not isinstance(defects, list):
        raise ValueError("criteria, checksRun, and defects must be arrays")
    for c in criteria:
        if c.get("status") not in ("pass", "fail", "unverifiable"):
            raise ValueError("invalid criterion status")
        if "criterion" not in c or "evidence" not in c:
            raise ValueError("criterion needs criterion and evidence")
    for c in checks:
        if "command" not in c or "exitCode" not in c or "summary" not in c:
            raise ValueError("checksRun entries need command, exitCode, summary")
        if not isinstance(c["exitCode"], int) or isinstance(c["exitCode"], bool):
            raise ValueError("exitCode must be an integer")
    for d in defects:
        for req in ("id", "severity", "source", "observed", "expected", "repro"):
            if req not in d:
                raise ValueError(f"defect missing {req}")
        if d["severity"] not in ("blocker", "major", "minor"):
            raise ValueError("invalid defect severity")
    return obj


def parse_pr(obj):
    if not isinstance(obj, dict):
        raise ValueError("report is not an object")
    if obj.get("status") not in ("created", "existing", "failed"):
        raise ValueError("invalid PR status")
    if obj["status"] != "failed" and not obj.get("url"):
        raise ValueError("url is required unless status is failed")
    return obj


def parse_closeout(obj):
    if not isinstance(obj, dict):
        raise ValueError("report is not an object")
    for key in ("storyId", "status"):
        if key not in obj:
            raise ValueError(f"missing {key}")
    if obj["status"] not in ("done", "failed"):
        raise ValueError("invalid closeout status")
    if obj["status"] == "failed":
        if not obj.get("error"):
            raise ValueError("error is required when status is failed")
        return obj
    for key in ("implementationMerged", "statusPrMerged"):
        if obj.get(key) is not True:
            raise ValueError(f"{key} must be true when status is done")
    if not obj.get("implementationPrUrl") or not obj.get("statusPrUrl"):
        raise ValueError("implementationPrUrl and statusPrUrl are required when status is done")
    return obj


def parse_learn(obj):
    if not isinstance(obj, dict):
        raise ValueError("report is not an object")
    for key in ("storyId", "verdict", "lessons"):
        if key not in obj:
            raise ValueError(f"missing {key}")
    if obj["verdict"] not in ("PROPOSE", "NONE"):
        raise ValueError("invalid learn verdict")
    lessons = obj["lessons"]
    if not isinstance(lessons, list):
        raise ValueError("lessons must be an array")
    if obj["verdict"] == "NONE" and lessons:
        raise ValueError("NONE cannot include lessons")
    if obj["verdict"] == "PROPOSE" and not lessons:
        raise ValueError("PROPOSE requires at least one lesson")
    allowed_roles = ("shared", "swe", "qe", "pr", "ci", "learn", "closeout")
    counts = {}
    for lesson in lessons:
        if not isinstance(lesson, dict):
            raise ValueError("each lesson must be an object")
        for req in ("role", "rule", "evidence", "target"):
            if req not in lesson or not str(lesson.get(req) or "").strip():
                raise ValueError(f"lesson missing {req}")
        role = lesson["role"]
        if role not in allowed_roles:
            raise ValueError("invalid lesson role")
        target = str(lesson["target"]).replace("\\", "/")
        if target.startswith("/") or ".." in Path(target).parts:
            raise ValueError("lesson target must stay inside .story-loop.crew/")
        if not target.startswith(".story-loop.crew/"):
            raise ValueError("lesson target must stay inside .story-loop.crew/")
        if target != f".story-loop.crew/{role}.md":
            raise ValueError(f"lesson target must be .story-loop.crew/{role}.md")
        counts[role] = counts.get(role, 0) + 1
        if counts[role] > 2:
            raise ValueError("at most two lessons per role")
        lesson["target"] = target
        lesson["rule"] = str(lesson["rule"]).strip()
        lesson["evidence"] = str(lesson["evidence"]).strip()
    return obj


def parse_ci(obj):
    if not isinstance(obj, dict):
        raise ValueError("report is not an object")
    for key in ("storyId", "verdict", "prUrl", "checks", "failures"):
        if key not in obj:
            raise ValueError(f"missing {key}")
    if obj["verdict"] not in ("PASS", "FAIL"):
        raise ValueError("invalid CI verdict")
    if not obj.get("prUrl"):
        raise ValueError("prUrl is required")
    checks = obj["checks"]
    failures = obj["failures"]
    if not isinstance(checks, list) or not isinstance(failures, list):
        raise ValueError("checks and failures must be arrays")
    for c in checks:
        if "name" not in c or "status" not in c:
            raise ValueError("check needs name and status")
        if c["status"] not in ("pass", "fail", "pending", "skipped"):
            raise ValueError("invalid check status")
    for f in failures:
        for req in ("name", "conclusion", "logExcerpt", "likelyCause"):
            if req not in f:
                raise ValueError(f"failure missing {req}")
    if obj["verdict"] == "PASS":
        if failures:
            raise ValueError("PASS cannot include failures")
        if any(c.get("status") in ("fail", "pending") for c in checks):
            raise ValueError("PASS requires every check to be pass or skipped")
        if not checks:
            raise ValueError("PASS requires at least one check")
    if obj["verdict"] == "FAIL" and not failures:
        raise ValueError("FAIL requires at least one failure")
    return obj


def ci_failures_as_defects(report):
    defects = []
    for i, failure in enumerate(report.get("failures") or [], start=1):
        defects.append({
            "id": f"CI-{i}",
            "severity": "blocker",
            "source": "CI",
            "file": failure.get("file") or "",
            "line": failure.get("line") or 0,
            "observed": f'{failure.get("name")}: {failure.get("conclusion")}. {failure.get("logExcerpt")}',
            "expected": "every pull request CI check passes",
            "repro": failure.get("likelyCause") or failure.get("name"),
        })
    return defects


def is_effective_pass(report):
    if report.get("verdict") != "PASS":
        return False
    if any(c.get("status") == "fail" for c in report.get("criteria") or []):
        return False
    if any(c.get("exitCode", 0) != 0 for c in report.get("checksRun") or []):
        return False
    return not any(d.get("severity") != "minor" for d in report.get("defects") or [])


def cmd_parse_qe(path):
    text = Path(path).read_text(encoding="utf-8")
    try:
        report = parse_qe(extract_json(text))
    except (ValueError, json.JSONDecodeError) as e:
        die(str(e))
    dump({"report": report, "effectivePass": is_effective_pass(report)})


def cmd_parse_pr(path):
    text = Path(path).read_text(encoding="utf-8")
    try:
        report = parse_pr(extract_json(text))
    except (ValueError, json.JSONDecodeError) as e:
        die(str(e))
    dump(report)


def cmd_parse_ci(path):
    text = Path(path).read_text(encoding="utf-8")
    try:
        report = parse_ci(extract_json(text))
    except (ValueError, json.JSONDecodeError) as e:
        die(str(e))
    dump({"report": report, "defects": ci_failures_as_defects(report)})


def cmd_parse_closeout(path):
    text = Path(path).read_text(encoding="utf-8")
    try:
        report = parse_closeout(extract_json(text))
    except (ValueError, json.JSONDecodeError) as e:
        die(str(e))
    dump(report)


def cmd_parse_learn(path):
    text = Path(path).read_text(encoding="utf-8")
    try:
        report = parse_learn(extract_json(text))
    except (ValueError, json.JSONDecodeError) as e:
        die(str(e))
    dump(report)


def cmd_get(path, dotted):
    obj = load_json_file(path)
    cur = obj
    for part in dotted.split("."):
        if isinstance(cur, dict):
            cur = cur.get(part)
        elif isinstance(cur, list) and part.isdigit():
            cur = cur[int(part)]
        else:
            cur = None
            break
    if cur is None:
        return
    if isinstance(cur, (dict, list)):
        dump(cur)
    elif isinstance(cur, bool):
        sys.stdout.write("true\n" if cur else "false\n")
    else:
        sys.stdout.write(str(cur) + "\n")


def cmd_merge_state(path, raw_json):
    p = Path(path)
    cur = load_json_file(p) if p.is_file() else {}
    patch = json.loads(raw_json)
    cur.update(patch)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(cur, indent=2) + "\n", encoding="utf-8")
    dump(cur)


def cmd_merge_state_file(path, patch_path):
    cmd_merge_state(path, Path(patch_path).read_text(encoding="utf-8"))


def cmd_emit_file(path):
    dump(load_json_file(path))


COMMANDS = {
    "load_config": lambda: cmd_load_config(sys.argv[2]),
    "resolve_story": lambda: cmd_resolve_story(sys.argv[2], sys.argv[3], sys.argv[4]),
    "preflight": lambda: cmd_preflight(sys.argv[2], sys.argv[3], sys.argv[4]),
    "static_checks": lambda: cmd_static_checks(sys.argv[2], sys.argv[3], sys.argv[4]),
    "parse_qe": lambda: cmd_parse_qe(sys.argv[2]),
    "parse_pr": lambda: cmd_parse_pr(sys.argv[2]),
    "parse_ci": lambda: cmd_parse_ci(sys.argv[2]),
    "parse_learn": lambda: cmd_parse_learn(sys.argv[2]),
    "parse_closeout": lambda: cmd_parse_closeout(sys.argv[2]),
    "get": lambda: cmd_get(sys.argv[2], sys.argv[3]),
    "merge_state": lambda: cmd_merge_state(sys.argv[2], sys.argv[3]),
    "merge_state_file": lambda: cmd_merge_state_file(sys.argv[2], sys.argv[3]),
    "emit_file": lambda: cmd_emit_file(sys.argv[2]),
}

cmd = sys.argv[1]
if cmd not in COMMANDS:
    die(f"unknown json command {cmd}")
COMMANDS[cmd]()
PY
}

storyloop_json_get() {
  storyloop_py get "$@"
}

storyloop_emit_json_file() {
  storyloop_py emit_file "$1"
}
