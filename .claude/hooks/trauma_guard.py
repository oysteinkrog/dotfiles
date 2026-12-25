#!/usr/bin/env python3
"""
Dynamic Trauma Guard for Project Hot Stove.
Reads from ~/.cass-memory/traumas.jsonl and .cass/traumas.jsonl to enforce safety.
"""
import importlib.util
import json
import sys
import re
from pathlib import Path

GLOBAL_TRAUMA_FILE = Path.home() / ".cass-memory" / "traumas.jsonl"

def find_repo_root():
    """Find the root of the current git repository."""
    try:
        curr = Path.cwd()
    except OSError:  # the folder is gone
        return None
    while curr != curr.parent:
        if (curr / ".git").exists():
            return curr
        curr = curr.parent
    return None

def load_traumas():
    """Load active traumas from global and project storage."""
    traumas = []
    
    # Load Global
    if GLOBAL_TRAUMA_FILE.exists():
        try:
            with open(GLOBAL_TRAUMA_FILE, "r", encoding="utf-8") as f:
                for line in f:
                    if line.strip():
                        try:
                            t = json.loads(line)
                            if isinstance(t, dict) and t.get("status") == "active":
                                traumas.append(t)
                        except:
                            pass
        except Exception:
            pass # Fail open on read error (don't block work if DB is corrupt)

    # Load Project
    repo_root = find_repo_root()
    if repo_root:
        repo_file = repo_root / ".cass" / "traumas.jsonl"
        if repo_file.exists():
            try:
                with open(repo_file, "r", encoding="utf-8") as f:
                    for line in f:
                        if line.strip():
                            try:
                                t = json.loads(line)
                                if isinstance(t, dict) and t.get("status") == "active":
                                    traumas.append(t)
                            except:
                                pass
            except Exception:
                pass

    return traumas

def judged_text(command):
    """The whole COMMAND, so also the text for `sh -c`, `eval`, `ssh` or a heredoc. Only a
    commit message and a note written with `cat > FILE` are taken out, by the shared parser,
    and only when it is sure that they are data."""
    try:
        path = Path(__file__).with_name("grove-worktree-detect.py")
        spec = importlib.util.spec_from_file_location("grove_worktree_detect", path)
        parser = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(parser)
        return parser.without_data(command)
    except Exception:
        return command


def check_command(command, traumas):
    """Check command against trauma patterns."""
    text = None
    for trauma in traumas:
        if not isinstance(trauma, dict):
            continue

        pattern = trauma.get("pattern")
        if not isinstance(pattern, str) or not pattern:
            continue
            
        try:
            # Case-insensitive match
            if re.search(pattern, command, re.IGNORECASE):
                if text is None:
                    text = judged_text(command)
                if re.search(pattern, text, re.IGNORECASE):
                    return trauma
        except re.error:
            continue
    return None

def main():
    # Read input from Claude/Generic Hook
    try:
        input_data = json.load(sys.stdin)
    except ValueError:
        # Not JSON, or not UTF-8: ignore
        sys.exit(0)

    if not isinstance(input_data, dict):
        # Fail open if the hook input isn't the expected object shape
        sys.exit(0)

    # Extract command
    # Claude Code format: {"tool_name": "Bash", "tool_input": {"command": "..."}}
    tool_name = input_data.get("tool_name")
    tool_input = input_data.get("tool_input") or {}
    if not isinstance(tool_input, dict):
        sys.exit(0)
    command = tool_input.get("command")

    # Only check Bash commands
    if tool_name != "Bash" or not isinstance(command, str) or not command:
        sys.exit(0)

    traumas = load_traumas()
    match = check_command(command, traumas)

    if match:
        trigger = match.get("trigger_event")
        if not isinstance(trigger, dict):
            trigger = {}
        msg = trigger.get("human_message") or "You previously caused a catastrophe with this command."
        ref = trigger.get("session_path") or "unknown"
        pattern = match.get("pattern") or "<unknown>"
        trauma_id = match.get("id") or "<unknown>"
        
        # Deny the command
        output = {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": (
                    f"BLOCKED by trauma_guard: the command matches a stored rule.\n"
                    f"Rule: {trauma_id}, pattern: {pattern}\n"
                    f"Reason: {msg}\n"
                    f"Reference: {ref}\n\n"
                    f"Do not change or switch off the rule. If you think it is wrong here, "
                    f"report it to manager-agentic."
                )
            }
        }
        print(json.dumps(output))
        sys.exit(0)

    # Allow
    sys.exit(0)

if __name__ == "__main__":
    main()
