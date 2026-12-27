#!/usr/bin/env python3
"""Parse a human GitHub comment into a continue/drop/wait/answer decision.

Comment bodies are untrusted. This script extracts only a decision token and a
capped answer string. It never treats the body as a command to execute.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from typing import Any

CONTINUE = {
    "continue",
    "resume",
    "proceed",
    "go",
    "yes",
    "ok",
    "okay",
    "y",
}
DROP = {
    "drop",
    "stop",
    "cancel",
    "abort",
    "no",
    "n",
}
WAIT = {
    "wait",
    "pause",
    "hold",
    "later",
}

PREFIX = re.compile(
    r"^(?:@?agent|/agent|agent)\s*[:\-]?\s*",
    re.IGNORECASE,
)
ASK_MARKER = re.compile(r"<!--\s*agent-comms-ask:", re.IGNORECASE)
MAX_ANSWER = 2000


def load_json(path: str) -> Any:
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def clean_text(value: str) -> str:
    text = "".join(ch for ch in value if ch == "\n" or ch == "\t" or ord(ch) >= 32)
    text = text.strip()
    if len(text) > MAX_ANSWER:
        text = text[:MAX_ANSWER]
    return text


def first_line(body: str) -> str:
    for line in body.splitlines():
        stripped = line.strip()
        if stripped:
            return stripped
    return ""


def normalize_token(line: str) -> str:
    text = PREFIX.sub("", line.strip())
    text = text.strip().strip("`").strip()
    text = re.sub(r"[.!?]+$", "", text).strip()
    return text


def option_keys(ask: dict[str, Any]) -> dict[str, str]:
    keys: dict[str, str] = {}
    for item in ask.get("options") or []:
        if not isinstance(item, dict):
            continue
        key = str(item.get("key") or "").strip()
        if not key:
            continue
        keys[key.lower()] = key
    return keys


def parse_body(body: str, ask: dict[str, Any]) -> dict[str, str]:
    raw = clean_text(body)
    line = normalize_token(first_line(raw))
    lowered = line.lower()
    options = option_keys(ask)

    if lowered in CONTINUE:
        return {"decision": "continue", "answer": raw}
    if lowered in DROP:
        return {"decision": "drop", "answer": raw}
    if lowered in WAIT:
        return {"decision": "wait", "answer": raw}
    if lowered in options:
        return {"decision": "answer", "answer": options[lowered]}

    # "continue with option B" still counts as continue; keep the full text.
    first_word = lowered.split()[0] if lowered else ""
    first_word = first_word.strip("`.,!?")
    if first_word in CONTINUE:
        return {"decision": "continue", "answer": raw}
    if first_word in DROP:
        return {"decision": "drop", "answer": raw}
    if first_word in WAIT:
        return {"decision": "wait", "answer": raw}
    if first_word in options:
        return {"decision": "answer", "answer": raw}

    if raw:
        return {"decision": "answer", "answer": raw}
    return {"decision": "unclear", "answer": ""}


def comment_id(comment: dict[str, Any]) -> int:
    value = comment.get("id")
    try:
        return int(value)
    except (TypeError, ValueError):
        return 0


def author_login(comment: dict[str, Any]) -> str:
    user = comment.get("user") or {}
    if isinstance(user, dict):
        return str(user.get("login") or "")
    return str(comment.get("author") or "")


def is_agent_comment(comment: dict[str, Any], ask: dict[str, Any]) -> bool:
    body = str(comment.get("body") or "")
    if ASK_MARKER.search(body):
        return True
    ask_id = str(ask.get("askId") or "")
    if ask_id and f"Ask id: `{ask_id}`" in body:
        return True
    agent = str(ask.get("agentLogin") or "").lower()
    author = author_login(comment).lower()
    # The posting account may also be the human. Only skip agent-authored
    # comments that look like asks, which the markers above already catch.
    if agent and author == agent and ASK_MARKER.search(body):
        return True
    return False


def allowed(comment: dict[str, Any], ask: dict[str, Any]) -> bool:
    authors = [str(a).lower() for a in (ask.get("allowedAuthors") or []) if a]
    if not authors:
        return False
    return author_login(comment).lower() in authors


def find_reply(ask: dict[str, Any], comments: list[Any]) -> dict[str, Any]:
    ask_comment_id = int(ask.get("commentId") or 0)
    seen_ask = ask_comment_id == 0
    for comment in comments:
        if not isinstance(comment, dict):
            continue
        cid = comment_id(comment)
        if not seen_ask:
            if cid == ask_comment_id:
                seen_ask = True
            continue
        if cid and ask_comment_id and cid <= ask_comment_id:
            continue
        if is_agent_comment(comment, ask):
            continue
        if not allowed(comment, ask):
            continue
        parsed = parse_body(str(comment.get("body") or ""), ask)
        if parsed["decision"] == "unclear":
            continue
        return {
            "found": True,
            "decision": parsed["decision"],
            "answer": parsed["answer"],
            "author": author_login(comment),
            "commentId": cid,
            "commentUrl": comment.get("html_url") or comment.get("url") or "",
            "createdAt": comment.get("created_at") or comment.get("createdAt") or "",
        }
    return {"found": False}


def main() -> int:
    parser = argparse.ArgumentParser(description="Parse a GitHub reply to an agent ask")
    parser.add_argument("--ask", required=True, help="Path to last-ask.json")
    parser.add_argument("--comments", required=True, help="Path to GitHub comments JSON array")
    args = parser.parse_args()

    ask = load_json(args.ask)
    comments = load_json(args.comments)
    if not isinstance(ask, dict):
        raise SystemExit("ask file must be a JSON object")
    if not isinstance(comments, list):
        raise SystemExit("comments file must be a JSON array")

    json.dump(find_reply(ask, comments), sys.stdout, indent=2)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
