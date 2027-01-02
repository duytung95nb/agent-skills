#!/usr/bin/env python3
"""Crew roster and role cards for the SWE/QE story loop.

  crew.py attach <config.json> <skill-dir> [asset-root] add the resolved roster to config
  crew.py card <skill-dir> <role> [asset-root]          print skill cards and asset extensions
  crew.py field <config.json> <role> <key>              print one roster field
  crew.py append-lessons <workdir> <proposal.json>      append accepted lessons to crew cards
  crew.py crew-paths-ok <workdir> [base-sha]            fail if paths outside .story-loop.crew changed
"""
import json
import subprocess
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
from agents import YamlError, parse_yaml  # noqa: E402

ROLES = ("swe", "qe", "pr", "ci", "learn", "closeout")
LESSON_ROLES = ("shared", "swe", "qe", "pr", "ci", "learn", "closeout")
FIELDS = ("model", "session", "writes", "report", "card")
SESSIONS = ("resume", "fresh")
WRITES = ("true", "false", "git-only", "crew-only")
REPORTS = ("none", "qe", "pr", "ci", "learn", "closeout")
CREW_DIR = ".story-loop.crew"
ROSTER_OVERLAY = ".story-loop.roster.yaml"
OVERLAY_FIELDS = ("model",)


def die(message):
    sys.exit(f"error: {message}")


def skill_dir_of(path):
    skill = Path(path).resolve()
    if not skill.is_dir():
        die(f"skill directory does not exist: {path}")
    return skill


def as_text(value, where):
    if isinstance(value, bool):
        return "true" if value else "false"
    if value is None:
        return ""
    if not isinstance(value, str):
        die(f"{where} must be a string")
    return value.strip()


def parse_crew_yaml(path):
    try:
        raw = parse_yaml(path.read_text(encoding="utf-8"))
    except (YamlError, OSError) as error:
        die(f"{path}: {error}")
    if not isinstance(raw, dict):
        die(f"{path}: top level must be a mapping")
    unknown = set(raw) - {"crew"}
    if unknown:
        die(f"{path}: unknown fields: " + ", ".join(sorted(unknown)))
    crew = raw.get("crew") or {}
    if not isinstance(crew, dict):
        die(f"{path}: crew must be a mapping")
    extra = sorted(set(crew) - set(ROLES))
    if extra:
        die(f"{path}: unknown roles: " + ", ".join(extra))
    return crew


def load_skill_roster(skill_dir):
    path = skill_dir / "crew" / "roster.yaml"
    if not path.is_file():
        die(f"crew roster is missing: {path}")
    crew = parse_crew_yaml(path)
    missing = [role for role in ROLES if role not in crew]
    if missing:
        die(f"{path}: missing roles: " + ", ".join(missing))
    out = {}
    for role in ROLES:
        settings = crew.get(role) or {}
        if not isinstance(settings, dict):
            die(f"{path}: crew.{role} must be a mapping")
        unknown_fields = set(settings) - set(FIELDS)
        if unknown_fields:
            die(f"{path}: unknown fields in crew.{role}: " + ", ".join(sorted(unknown_fields)))
        clean = {}
        for field in FIELDS:
            if field not in settings:
                die(f"{path}: crew.{role}.{field} is required")
            clean[field] = as_text(settings[field], f"crew.{role}.{field}")
        if not clean["model"] or any(ch.isspace() for ch in clean["model"]):
            die(f"{path}: crew.{role}.model must be a single model id")
        if clean["session"] not in SESSIONS:
            die(f"{path}: crew.{role}.session must be resume or fresh")
        if clean["writes"] not in WRITES:
            die(f"{path}: crew.{role}.writes must be true, false, git-only, or crew-only")
        if clean["report"] not in REPORTS:
            die(f"{path}: crew.{role}.report must be none, qe, pr, ci, learn, or closeout")
        card = skill_dir / clean["card"]
        if not card.is_file():
            die(f"{path}: crew.{role}.card does not exist: {clean['card']}")
        if Path(clean["card"]).is_absolute() or ".." in Path(clean["card"]).parts:
            die(f"{path}: crew.{role}.card must be a relative path inside the skill")
        out[role] = clean
    shared = skill_dir / "crew" / "shared.md"
    if not shared.is_file():
        die(f"shared crew card is missing: {shared}")
    return out


def apply_roster_overlay(roster, path):
    crew = parse_crew_yaml(path)
    for role, settings in crew.items():
        settings = settings or {}
        if not isinstance(settings, dict):
            die(f"{path}: crew.{role} must be a mapping")
        unknown_fields = set(settings) - set(OVERLAY_FIELDS)
        if unknown_fields:
            die(
                f"{path}: unknown fields in crew.{role}: "
                + ", ".join(sorted(unknown_fields))
                + "; asset roster overlay may set only model. session, writes, report, and card stay on crew/roster.yaml"
            )
        if "model" not in settings:
            continue
        model = as_text(settings["model"], f"crew.{role}.model")
        if not model or any(ch.isspace() for ch in model):
            die(f"{path}: crew.{role}.model must be a single model id")
        roster[role]["model"] = model
    return roster


def load_roster(skill_dir, asset_root=""):
    out = load_skill_roster(skill_dir)
    if not asset_root:
        return out
    overlay = Path(asset_root).resolve() / ROSTER_OVERLAY
    if overlay.is_file():
        apply_roster_overlay(out, overlay)
    return out


def read_card(path):
    text = path.read_text(encoding="utf-8").strip()
    if not text:
        die(f"crew card is empty: {path}")
    return text


def read_extension(path):
    if not path.is_file():
        return ""
    return path.read_text(encoding="utf-8").strip()


def cmd_attach(config_path, skill_path, asset_root=""):
    config = json.loads(Path(config_path).read_text(encoding="utf-8"))
    config["crew"] = load_roster(skill_dir_of(skill_path), asset_root)
    json.dump(config, sys.stdout, indent=2)
    sys.stdout.write("\n")


def cmd_card(skill_path, role, asset_root=""):
    if role not in ROLES:
        die(f"unknown crew role {role}")
    skill_dir = skill_dir_of(skill_path)
    roster = load_roster(skill_dir)
    parts = [
        "Crew card. The task rules later in this prompt take precedence over it.",
        "",
        read_card(skill_dir / "crew" / "shared.md"),
        "",
        read_card(skill_dir / roster[role]["card"]),
    ]
    if asset_root:
        root = Path(asset_root).resolve()
        crew_dir = root / CREW_DIR
        shared_ext = read_extension(crew_dir / "shared.md")
        role_ext = read_extension(crew_dir / f"{role}.md")
        if shared_ext:
            parts += ["", "Asset repo crew extension (.story-loop.crew/shared.md). This extends the skill card; it does not replace it.", "", shared_ext]
        if role_ext:
            parts += ["", f"Asset repo crew extension (.story-loop.crew/{role}.md). This extends the skill card; it does not replace it.", "", role_ext]
    sys.stdout.write("\n".join(parts) + "\n\n")


def cmd_field(config_path, role, key):
    if role not in ROLES:
        die(f"unknown crew role {role}")
    if key not in FIELDS:
        die(f"unknown crew field {key}")
    config = json.loads(Path(config_path).read_text(encoding="utf-8"))
    crew = config.get("crew") or {}
    settings = crew.get(role) or {}
    value = settings.get(key)
    if not value:
        die(f"crew.{role}.{key} is missing from the resolved config")
    sys.stdout.write(str(value))


def expected_target(role):
    return f"{CREW_DIR}/{role}.md"


def inside_crew(rel):
    path = Path(rel)
    if path.is_absolute() or ".." in path.parts:
        return False
    parts = path.parts
    return len(parts) >= 2 and parts[0] == CREW_DIR


def git(cwd, *args):
    return subprocess.check_output(["git", "-C", str(cwd), *args], stderr=subprocess.DEVNULL)


def changed_paths(cwd, base_sha=""):
    names = set()
    if base_sha:
        raw = git(cwd, "diff", "--name-only", "-z", base_sha, "HEAD")
        names.update(p for p in raw.decode("utf-8", "replace").split("\0") if p)
        raw = git(cwd, "diff", "--name-only", "-z", "HEAD")
        names.update(p for p in raw.decode("utf-8", "replace").split("\0") if p)
    else:
        raw = git(cwd, "diff", "--name-only", "-z", "HEAD")
        names.update(p for p in raw.decode("utf-8", "replace").split("\0") if p)
        raw = git(cwd, "diff", "--name-only", "-z", "--cached")
        names.update(p for p in raw.decode("utf-8", "replace").split("\0") if p)
    raw = git(cwd, "ls-files", "-o", "--exclude-standard", "-z")
    names.update(p for p in raw.decode("utf-8", "replace").split("\0") if p)
    status = git(cwd, "status", "--porcelain", "-z")
    for entry in status.decode("utf-8", "replace").split("\0"):
        if not entry:
            continue
        path = entry[3:] if len(entry) > 3 else entry
        if " -> " in path:
            path = path.split(" -> ", 1)[1]
        if path:
            names.add(path)
    return sorted(names)


def cmd_crew_paths_ok(workdir, base_sha=""):
    cwd = Path(workdir).resolve()
    if not cwd.is_dir():
        die(f"learn worktree does not exist: {workdir}")
    bad = [path for path in changed_paths(cwd, base_sha) if not inside_crew(path) and not path.startswith(".story-loop/")]
    if bad:
        die("learn worktree changed paths outside .story-loop.crew/: " + ", ".join(bad))
    sys.stdout.write("ok\n")


def cmd_append_lessons(workdir, proposal_path):
    cwd = Path(workdir).resolve()
    report = json.loads(Path(proposal_path).read_text(encoding="utf-8"))
    lessons = report.get("lessons") or []
    written = []
    for lesson in lessons:
        role = lesson["role"]
        target = lesson["target"]
        rule = lesson["rule"].strip()
        if not inside_crew(target) or target != expected_target(role):
            die(f"lesson target must be {expected_target(role)}")
        path = cwd / target
        path.parent.mkdir(parents=True, exist_ok=True)
        existing = path.read_text(encoding="utf-8") if path.is_file() else ""
        bullet = f"- {rule}"
        if bullet in existing.splitlines():
            continue
        if existing and not existing.endswith("\n"):
            existing += "\n"
        if not existing.strip():
            title = "Shared" if role == "shared" else ("Closeout" if role == "closeout" else role.upper())
            existing = f"# {title} extensions\n\nThese rules extend the skill {title} card. They do not replace it.\n"
        if not existing.endswith("\n"):
            existing += "\n"
        if not existing.endswith("\n\n"):
            existing += "\n"
        path.write_text(existing + bullet + "\n", encoding="utf-8")
        written.append(target)
    json.dump({"written": written}, sys.stdout, indent=2)
    sys.stdout.write("\n")


def main(argv):
    if len(argv) < 2:
        die("usage: crew.py attach|card|field|append-lessons|crew-paths-ok ...")
    command = argv[1]
    if command == "attach" and len(argv) in (4, 5):
        cmd_attach(argv[2], argv[3], argv[4] if len(argv) == 5 else "")
        return
    if command == "card" and len(argv) in (4, 5):
        cmd_card(argv[2], argv[3], argv[4] if len(argv) == 5 else "")
        return
    if command == "field" and len(argv) == 5:
        cmd_field(argv[2], argv[3], argv[4])
        return
    if command == "append-lessons" and len(argv) == 4:
        cmd_append_lessons(argv[2], argv[3])
        return
    if command == "crew-paths-ok" and len(argv) in (3, 4):
        cmd_crew_paths_ok(argv[2], argv[3] if len(argv) == 4 else "")
        return
    die("usage: crew.py attach <config.json> <skill-dir> [asset-root] | card <skill-dir> <role> [asset-root] | field <config.json> <role> <key> | append-lessons <workdir> <proposal.json> | crew-paths-ok <workdir> [base-sha]")


if __name__ == "__main__":
    main(sys.argv)
