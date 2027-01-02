#!/usr/bin/env python3
"""Per-agent settings for the SWE/QE story loop, read from a YAML file.

  agents.py merge <config.json> <agents.yaml>   print config with an "agents" key
  agents.py block <config.json> <swe|qe|pr|ci|learn|closeout>  print that agent's prompt block

The standard library has no YAML parser, so this reads a strict subset:
nested mappings, lists of strings, plain or quoted strings, "|" and ">"
blocks, and comments. Anything else is an error, never a silent guess.
"""
import json
import re
import sys
from pathlib import Path

ROLES = ("swe", "qe", "pr", "ci", "learn", "closeout")
TEXT_FIELDS = ("model", "persona")
LIST_FIELDS = ("instructions", "context", "skills")
KEY = re.compile(r"^([A-Za-z_][A-Za-z0-9_-]*):(?:\s+(.*))?$")


class YamlError(ValueError):
    def __init__(self, index, message):
        super().__init__(f"line {index + 1}: {message}")


def indent_of(line):
    return len(line) - len(line.lstrip(" "))


def next_content(lines, i):
    while i < len(lines) and (not lines[i].strip() or lines[i].lstrip().startswith("#")):
        i += 1
    return i


def is_item(text):
    return text == "-" or text.startswith("- ")


def scalar(text, i):
    text = text.strip()
    if not text or text.startswith("#"):
        return None
    quoted = re.match(r"""^("(?:[^"\\]|\\.)*"|'(?:[^']|'')*')(?:\s+#.*)?$""", text)
    if quoted:
        body = quoted.group(1)
        if body[0] == "'":
            return body[1:-1].replace("''", "'")
        try:
            return json.loads(body)
        except ValueError:
            raise YamlError(i, "unsupported escape in double-quoted string")
    text = re.split(r"\s+#", text, maxsplit=1)[0]
    if text == "[]":
        return []
    if text in ("null", "~"):
        return None
    if text[0] in "[]{}&*!|>%@`\"'," or is_item(text):
        raise YamlError(i, f"unsupported value {text!r}; quote it to use it as text")
    if ": " in text or text.endswith(":"):
        raise YamlError(i, "text containing ':' must be quoted")
    return text


def block_scalar(lines, i, parent_indent, style):
    body = []
    indent = None
    while i < len(lines):
        line = lines[i]
        if line.strip():
            if indent_of(line) <= parent_indent:
                break
            if indent is None:
                indent = indent_of(line)
            elif indent_of(line) < indent:
                raise YamlError(i, "bad indentation inside a text block")
        body.append(line[indent:] if indent is not None else "")
        i += 1
    text = "\n".join(body).strip("\n")
    if style == ">":
        text = re.sub(r"(?<!\n)\n(?!\n)", " ", text)
    return text, i


def value(lines, i, indent, rest):
    """Parse what follows "key:" or "-" on line i. Returns (value, next line)."""
    rest = (rest or "").strip()
    if rest[:1] in ("|", ">"):
        if not re.match(r"^[|>][-+]?(\s+#.*)?$", rest):
            raise YamlError(i, "unsupported text block header")
        return block_scalar(lines, i + 1, indent, rest[0])
    if rest and not rest.startswith("#"):
        return scalar(rest, i), i + 1
    j = next_content(lines, i + 1)
    if j < len(lines):
        child = indent_of(lines[j])
        # A list may sit at the same indent as the key that owns it.
        if child > indent or (child == indent and is_item(lines[j].strip())
                              and not is_item(lines[i].strip())):
            return node(lines, j, child)
    return None, i + 1


def node(lines, i, indent):
    listing = is_item(lines[i].strip())
    out = [] if listing else {}
    while i < len(lines):
        if indent_of(lines[i]) < indent:
            break
        if indent_of(lines[i]) > indent:
            raise YamlError(i, "unexpected indentation")
        text = lines[i].strip()
        if listing:
            if not is_item(text):
                break
            item, end = value(lines, i, indent, text[1:])
            if not isinstance(item, str):
                raise YamlError(i, "list entries must be strings")
            out.append(item)
        else:
            match = KEY.match(text)
            if not match:
                raise YamlError(i, "expected 'key: value'")
            key = match.group(1)
            if key in out:
                raise YamlError(i, f"duplicate key {key!r}")
            out[key], end = value(lines, i, indent, match.group(2))
        i = next_content(lines, end)
    return out, i


def parse_yaml(text):
    lines = text.lstrip("\ufeff").splitlines()
    for i, line in enumerate(lines):
        if line[: len(line) - len(line.lstrip())].count("\t"):
            raise YamlError(i, "indent with spaces, not tabs")
    i = next_content(lines, 0)
    if i < len(lines) and lines[i].strip() == "---":
        i = next_content(lines, i + 1)
    if i >= len(lines):
        return {}
    result, end = node(lines, i, indent_of(lines[i]))
    if end < len(lines):
        raise YamlError(end, "unexpected content")
    return result


def check_keys(obj, allowed, where):
    if not isinstance(obj, dict):
        raise ValueError(f"{where} must be a mapping")
    unknown = set(obj) - set(allowed)
    if unknown:
        raise ValueError(f"unknown fields in {where}: " + ", ".join(sorted(unknown)))


def validate(raw):
    check_keys(raw, ("agents",), "the top level")
    agents = raw.get("agents") or {}
    check_keys(agents, ROLES, "agents")
    out = {}
    for role, settings in agents.items():
        settings = settings or {}
        check_keys(settings, TEXT_FIELDS + LIST_FIELDS, f"agents.{role}")
        clean = {}
        for field, val in settings.items():
            if val is None or val == "" or val == []:
                continue
            if field in TEXT_FIELDS and not isinstance(val, str):
                raise ValueError(f"agents.{role}.{field} must be a string")
            if field in LIST_FIELDS and not isinstance(val, list):
                raise ValueError(f"agents.{role}.{field} must be a list")
            clean[field] = val
        if re.search(r"\s", clean.get("model", "")):
            raise ValueError(f"agents.{role}.model must be a single model id")
        out[role] = clean
    return out


def prompt_block(settings):
    if not any(field in settings for field in ("persona",) + LIST_FIELDS):
        return ""
    lines = ["Settings for your role. The task rules in this prompt take precedence over them."]
    if "persona" in settings:
        lines += ["", "Persona:", settings["persona"]]
    for field, title in (
        ("instructions", "Additional instructions:"),
        ("context", "Also read before working:"),
        ("skills", "Read and follow these skills:"),
    ):
        if field in settings:
            lines += ["", title] + [f"- {item}" for item in settings[field]]
    return "\n".join(lines) + "\n\n"


def main(argv):
    command, config_path, arg = argv
    config = json.loads(Path(config_path).read_text(encoding="utf-8"))
    if command == "block":
        sys.stdout.write(prompt_block((config.get("agents") or {}).get(arg) or {}))
        return
    path = Path(arg)
    try:
        config["agents"] = validate(parse_yaml(path.read_text(encoding="utf-8"))) if path.is_file() else {}
    except (ValueError, OSError) as error:
        sys.exit(f"error: {path}: {error}")
    json.dump(config, sys.stdout, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main(sys.argv[1:])
