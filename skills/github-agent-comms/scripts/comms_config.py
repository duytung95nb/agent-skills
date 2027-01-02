#!/usr/bin/env python3
"""Load github-agent-comms config without printing secrets.

Commands:
  status              JSON presence report for check-keys.sh
  auth-mode           app | pat | partial | none
  get NAME            Print a non-secret config value
  capture-gh-token    Print GH_TOKEN for the calling script to capture
  private-key-path    Print the resolved private key path
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

PLACEHOLDER_PREFIXES = ("YOUR_", "PASTE_YOUR", "REPLACE_ME")
SECRET_NAMES = {
    "GH_TOKEN",
    "GITHUB_APP_PRIVATE_KEY",
}
PUBLIC_NAMES = {
    "GITHUB_APP_ID",
    "GITHUB_APP_INSTALLATION_ID",
    "GITHUB_APP_PRIVATE_KEY_PATH",
    "GITHUB_NOTIFY_LOGIN",
    "GH_TOKEN",
    "GITHUB_APP_PRIVATE_KEY",
}


def skill_dir() -> Path:
    return Path(__file__).resolve().parent.parent


def repo_root() -> Path | None:
    cwd = Path.cwd()
    for path in [cwd, *cwd.parents]:
        if (path / ".git").exists():
            return path
    return None


def parse_dotenv(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return values
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export ") :].strip()
        if "=" not in line:
            continue
        name, val = line.split("=", 1)
        name = name.strip()
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
            val = val[1:-1]
        if name:
            values[name] = val
    return values


def dotenv_files() -> list[tuple[str, Path]]:
    files: list[tuple[str, Path]] = []
    root = repo_root()
    if root is not None:
        files.append((".env.local", root / ".env.local"))
        files.append((".env", root / ".env"))
    skill = skill_dir()
    files.append(("skill .env.local", skill / ".env.local"))
    files.append(("skill .env", skill / ".env"))
    return files


def is_placeholder(value: str | None) -> bool:
    if value is None:
        return True
    text = value.strip()
    if not text:
        return True
    upper = text.upper()
    return any(upper.startswith(prefix) or prefix in upper for prefix in PLACEHOLDER_PREFIXES)


def lookup(name: str) -> tuple[str, str]:
    env_val = os.environ.get(name)
    if env_val is not None and not is_placeholder(env_val):
        return env_val, "environment"
    for source, path in dotenv_files():
        if not path.is_file():
            continue
        parsed = parse_dotenv(path)
        if name in parsed and not is_placeholder(parsed[name]):
            return parsed[name], source
    return "", ""


def default_key_path() -> Path:
    return skill_dir() / "github-app.private-key.pem"


def resolve_key_path() -> tuple[Path | None, str]:
    inline, inline_source = lookup("GITHUB_APP_PRIVATE_KEY")
    if inline:
        return None, inline_source
    configured, source = lookup("GITHUB_APP_PRIVATE_KEY_PATH")
    if configured:
        path = Path(configured).expanduser()
        if not path.is_absolute():
            path = skill_dir() / path
        return path, source
    path = default_key_path()
    if path.is_file():
        return path, "skill file"
    return path, ""


def pem_looks_real(text: str) -> bool:
    return "BEGIN" in text and "PRIVATE KEY" in text and not is_placeholder(text)


def private_key_status() -> dict[str, object]:
    inline, inline_source = lookup("GITHUB_APP_PRIVATE_KEY")
    if inline:
        return {
            "ok": pem_looks_real(inline),
            "name": "GITHUB_APP_PRIVATE_KEY",
            "source": inline_source,
        }
    path, source = resolve_key_path()
    if path is None:
        return {"ok": False, "name": "GITHUB_APP_PRIVATE_KEY_PATH"}
    if not path.is_file():
        return {
            "ok": False,
            "name": "GITHUB_APP_PRIVATE_KEY_PATH",
            "path": str(path.name),
        }
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return {"ok": False, "name": "GITHUB_APP_PRIVATE_KEY_PATH"}
    ok = pem_looks_real(text)
    payload: dict[str, object] = {
        "ok": ok,
        "name": "GITHUB_APP_PRIVATE_KEY_PATH",
        "source": source or "skill file",
    }
    return payload


def field_status(name: str) -> dict[str, object]:
    value, source = lookup(name)
    if not value:
        return {"ok": False, "name": name}
    return {"ok": True, "name": name, "source": source}


def app_partial() -> bool:
    app_id, _ = lookup("GITHUB_APP_ID")
    notify, _ = lookup("GITHUB_NOTIFY_LOGIN")
    key = private_key_status()
    filled = [bool(app_id), bool(notify), bool(key.get("ok"))]
    return any(filled) and not all(filled)


def app_ready() -> bool:
    app_id, _ = lookup("GITHUB_APP_ID")
    notify, _ = lookup("GITHUB_NOTIFY_LOGIN")
    return bool(app_id) and bool(notify) and bool(private_key_status().get("ok"))


def auth_mode() -> str:
    if app_ready():
        return "app"
    if app_partial():
        return "partial"
    token, _ = lookup("GH_TOKEN")
    if token:
        return "pat"
    return "none"


def status_payload() -> dict[str, object]:
    token, token_source = lookup("GH_TOKEN")
    github_token: dict[str, object]
    if token:
        github_token = {"ok": True, "name": "GH_TOKEN", "source": token_source}
    else:
        github_token = {"ok": False, "name": "GH_TOKEN"}
    app = {
        "ok": app_ready(),
        "appId": field_status("GITHUB_APP_ID"),
        "installationId": field_status("GITHUB_APP_INSTALLATION_ID"),
        "privateKey": private_key_status(),
        "notifyLogin": field_status("GITHUB_NOTIFY_LOGIN"),
    }
    mode = auth_mode()
    return {
        "auth": mode,
        "githubApp": app,
        "githubToken": github_token,
        "ok": mode in {"app", "pat"},
    }


def main() -> int:
    if len(sys.argv) < 2:
        sys.stderr.write("usage: comms_config.py status|auth-mode|get NAME|private-key-path\n")
        return 2
    command = sys.argv[1]
    if command == "status":
        json.dump(status_payload(), sys.stdout, indent=2)
        sys.stdout.write("\n")
        return 0 if status_payload()["ok"] else 1
    if command == "auth-mode":
        sys.stdout.write(auth_mode() + "\n")
        return 0
    if command == "get":
        if len(sys.argv) != 3 or sys.argv[2] not in PUBLIC_NAMES:
            sys.stderr.write("error: unknown config name\n")
            return 2
        name = sys.argv[2]
        if name in SECRET_NAMES:
            sys.stderr.write("error: refusing to print a secret\n")
            return 2
        value, _ = lookup(name)
        sys.stdout.write(value)
        return 0 if value else 1
    if command == "capture-gh-token":
        value, _ = lookup("GH_TOKEN")
        if not value:
            return 1
        sys.stdout.write(value)
        return 0
    if command == "private-key-path":
        path, _ = resolve_key_path()
        if path is None:
            return 1
        sys.stdout.write(str(path))
        return 0
    sys.stderr.write("error: unknown command\n")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
