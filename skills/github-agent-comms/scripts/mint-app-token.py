#!/usr/bin/env python3
"""Mint a GitHub App installation token. Prints JSON with token, slug, and login.

The token is written only to stdout for the calling script to capture. Do not
log this output.
"""
from __future__ import annotations

import json
import os
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
import comms_config  # noqa: E402

API = "https://api.github.com"


def b64url(data: bytes) -> str:
    import base64

    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def die(message: str) -> None:
    sys.stderr.write(f"error: {message}\n")
    raise SystemExit(1)


def origin_repo() -> str:
    try:
        url = subprocess.check_output(
            ["git", "remote", "get-url", "origin"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        die("origin remote is missing")
    if url.endswith(".git"):
        url = url[:-4]
    patterns = (
        r"^git@[^:]+:([^/]+)/([^/]+)$",
        r"^ssh://(?:git@)?[^/]+/([^/]+)/([^/]+)$",
        r"^https?://[^/]+/([^/]+)/([^/]+)$",
    )
    import re

    for pat in patterns:
        match = re.match(pat, url)
        if match:
            return f"{match.group(1)}/{match.group(2)}"
    die("cannot parse origin remote as owner/name")
    return ""


def write_inline_key(pem: str) -> str:
    handle = tempfile.NamedTemporaryFile("w", delete=False, prefix="gha-key-", suffix=".pem")
    try:
        os.chmod(handle.name, 0o600)
        handle.write(pem)
        if not pem.endswith("\n"):
            handle.write("\n")
        handle.close()
        return handle.name
    except Exception:
        handle.close()
        os.unlink(handle.name)
        raise


def load_key_path() -> tuple[str, bool]:
    inline, _ = comms_config.lookup("GITHUB_APP_PRIVATE_KEY")
    if inline:
        if not comms_config.pem_looks_real(inline):
            die("GITHUB_APP_PRIVATE_KEY is still a placeholder")
        return write_inline_key(inline), True
    path, _ = comms_config.resolve_key_path()
    if path is None or not path.is_file():
        die("GitHub App private key file is missing. Fill github-app.private-key.pem")
    text = path.read_text(encoding="utf-8", errors="replace")
    if not comms_config.pem_looks_real(text):
        die("GitHub App private key is still a placeholder. Paste the downloaded .pem contents")
    return str(path), False


def sign_jwt(app_id: str, key_path: str) -> str:
    now = int(time.time())
    header = b64url(json.dumps({"alg": "RS256", "typ": "JWT"}, separators=(",", ":")).encode())
    payload = b64url(
        json.dumps(
            {"iat": now - 60, "exp": now + 540, "iss": str(app_id)},
            separators=(",", ":"),
        ).encode()
    )
    unsigned = f"{header}.{payload}".encode()
    try:
        signature = subprocess.check_output(
            ["openssl", "dgst", "-sha256", "-sign", key_path],
            input=unsigned,
        )
    except FileNotFoundError:
        die("openssl is required to sign the GitHub App JWT")
    except subprocess.CalledProcessError:
        die("openssl could not sign with the GitHub App private key")
    return f"{header}.{payload}.{b64url(signature)}"


def ssl_context() -> ssl.SSLContext:
    try:
        import certifi

        return ssl.create_default_context(cafile=certifi.where())
    except Exception:
        return ssl.create_default_context()


def api(jwt: str, method: str, path: str, body: dict | None = None) -> dict:
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(
        API + path,
        data=data,
        method=method,
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {jwt}",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "github-agent-comms",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=30, context=ssl_context()) as response:
            raw = response.read().decode()
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode(errors="replace")
        die(f"GitHub App auth failed ({exc.code}) for {path}: {detail[:300]}")
    except urllib.error.URLError as exc:
        die(f"GitHub App auth could not reach GitHub: {exc.reason}")
    if not raw:
        return {}
    parsed = json.loads(raw)
    if not isinstance(parsed, dict):
        die("GitHub App auth returned unexpected JSON")
    return parsed


def main() -> int:
    app_id, _ = comms_config.lookup("GITHUB_APP_ID")
    if not app_id:
        die("GITHUB_APP_ID is not set. Fill the skill .env placeholder")
    key_path, temp_key = load_key_path()
    try:
        jwt = sign_jwt(app_id, key_path)
        app = api(jwt, "GET", "/app")
        slug = str(app.get("slug") or "")
        if not slug:
            die("GitHub App auth could not read the app slug")
        installation_id, _ = comms_config.lookup("GITHUB_APP_INSTALLATION_ID")
        if not installation_id:
            repo = origin_repo()
            installation = api(jwt, "GET", f"/repos/{repo}/installation")
            installation_id = str(installation.get("id") or "")
        if not installation_id:
            die("GitHub App installation id is missing. Install the app on this repository")
        token_payload = api(jwt, "POST", f"/app/installations/{installation_id}/access_tokens")
        token = str(token_payload.get("token") or "")
        if not token:
            die("GitHub App installation token was empty")
        json.dump(
            {
                "token": token,
                "slug": slug,
                "login": f"{slug}[bot]",
                "installationId": installation_id,
            },
            sys.stdout,
        )
        sys.stdout.write("\n")
        return 0
    finally:
        if temp_key:
            try:
                os.unlink(key_path)
            except OSError:
                pass


if __name__ == "__main__":
    raise SystemExit(main())
