"""PreToolUse hook for Write and Edit: block a change that grows a file past 600 lines.

Reads the hook event as JSON on stdin. Exit 2 blocks the tool call and shows stderr to Claude.
A file that is already too long may still be edited as long as it does not get longer.
"""
import json
import os
import sys

LIMIT = 600  # hard stop; the guidance in the prompts is about 300
# Data and generated files are exempt; the limit is for files people read.
SKIP = {".json", ".lock", ".csv", ".svg", ".log", ".unity", ".prefab", ".meta", ".asset", ".tscn", ".tres"}


def count(text):
    return text.count("\n") + (1 if text and not text.endswith("\n") else 0)


def main():
    try:
        tool_input = json.load(sys.stdin.buffer).get("tool_input") or {}
    except ValueError:
        return 0  # never block on an event this hook cannot read
    path = tool_input.get("file_path") or ""
    if os.path.splitext(path)[1].lower() in SKIP:
        return 0
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            old = fh.read()
    except OSError:
        old = ""
    if "content" in tool_input:
        new = tool_input["content"]
    elif "old_string" in tool_input:
        times = -1 if tool_input.get("replace_all") else 1
        new = old.replace(tool_input["old_string"], tool_input.get("new_string", ""), times)
    else:
        return 0
    before, after = count(old), count(new)
    if after > LIMIT and after > before:
        print(f"{path}: {after} lines, the limit is {LIMIT}. Split the file by responsibility instead.", file=sys.stderr)
        return 2
    return 0


sys.exit(main())
