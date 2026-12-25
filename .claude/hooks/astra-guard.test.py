#!/usr/bin/env python3
"""Tests for astra-guard.py. Run: python3 astra-guard.test.py

Only the check functions are called, on text. No codex command runs.
"""

import importlib.util
import re
import sys
from pathlib import Path

SRC = Path(__file__).with_name("astra-guard.py")
spec = importlib.util.spec_from_file_location("astra_guard", SRC)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

RULES = Path(__file__).resolve().parents[2] / "agents/AGENTS.md"
OFF = "--disable shell_tool --disable unified_exec --disable code_mode_host"
B, OK = True, False

# (command, should_block)
cases = [
    # --- tools on, or effort above high ---
    ("codex exec -m gpt-6.3-astra 'review this'", B),
    ("timeout 900 codex exec -m gpt-6.2-astra - < prompt.md", B),
    ("cd /var/tmp/claude/x && codex exec --model gpt-6.3-astra -s read-only x", B),
    ("codex exec --model=gpt-6.3-astra x", B),
    ("codex exec -c model=gpt-6.3-astra x", B),
    (f"codex exec -m gpt-6.3-astra -c model_reasoning_effort=xhigh {OFF} x", B),
    ("env A=1 nohup codex exec -m gpt-6.3-astra x", B),
    # --- the bounded form ---
    (f"timeout 900 codex exec -m gpt-6.3-astra -c model_reasoning_effort=medium {OFF} -o out.md - < prompt.md", OK),
    (f"codex exec -m gpt-6.3-astra -c model_reasoning_effort=high {OFF} x", OK),
    ("codex exec -m gpt-6.3-astra -c features.shell_tool=false x", OK),
    # --- not an Astra call ---
    ("codex exec -m gpt-6.2-sol 'fix the test'", OK),
    ("codex exec --help", OK),
    ("codex exec -m gpt-6.3-astra --help", OK),
    ("echo 'codex exec -m gpt-6.3-astra x'", OK),
    ("cat > note.md <<'EOF'\nit's this:\ncodex login\nEOF", OK),
    # --- found by reading, 2026-12-25: another model, and Astra only named in the prompt ---
    ("codex exec -m gpt-6.2-sol 'compare your answer with gpt-6.3-astra'", OK),
    ("codex exec --model=gpt-6.2-sol 'why is gpt-6.3-astra slow?'", OK),
]


def blocked(command):
    return any(guard.problems(args) for args in guard.codex_segments(command))


def main():
    fails = 0
    for command, want in cases:
        got = blocked(command)
        if got != want:
            fails += 1
            print(f"FAIL block={got} want={want}  {command!r}")

    # The advice must follow the rule file: same model, a fixed folder, no mktemp folder.
    advice = guard.BOUNDED.replace("ASTRA_MODEL", guard.astra_model())
    in_rules = re.search(r"codex exec -m (gpt-[0-9.]+-astra) \\\n", RULES.read_text())
    checks = {
        "the rule file has a recipe": in_rules is not None,
        "same model as the rule file": bool(in_rules) and in_rules.group(1) in advice,
        "fixed folder": "mkdir /var/tmp/claude/astra/" in advice,
        "no mktemp folder": "$(mktemp" not in advice,
        "the advice passes this guard": not blocked(
            advice[advice.index("cd /var/tmp") :].replace("<", "").replace(">", "")
        ),
    }
    for name, good in checks.items():
        if not good:
            fails += 1
            print(f"FAIL advice: {name}")
    total = len(cases) + len(checks)
    print(f"{total - fails}/{total} correct")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
