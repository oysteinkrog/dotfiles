#!/usr/bin/env python3
"""Tests for systemd-run-slice-guard.sh. Run: python3 systemd-run-slice-guard.test.py

The hook only reads the text of the command. No example command runs.
"""

import json
import subprocess
import sys
from pathlib import Path

HOOK = str(Path(__file__).with_name("systemd-run-slice-guard.sh"))
NOTE, QUIET = True, False

# (command, should_give_the_notice)
cases = [
    ("systemd-run --user --unit=x python3 work.py", NOTE),
    ("systemd-run --user --scope ./bench", NOTE),
    ("systemd-run --user --unit=x ./bench; heavy-build cargo test", NOTE),
    ("systemd-run --user --slice=builds.slice --scope ./bench", QUIET),
    ("systemd-run --user -p Slice=builds.slice ./bench", QUIET),
    ("systemd-run --scope ./bench", QUIET),
    ("systemctl --user status x", QUIET),
    ("systemd-run --user ./bench # noqa: systemd-run-slice", QUIET),
    # Found by reading, 2026-12-25: build-guard told agents to use this form.
    ("systemd-run --user --unit=x --collect --same-dir heavy-build cargo test", QUIET),
    ("systemd-run --user --unit=x job submit -- ./bench", QUIET),
    ("systemd-run --user --unit=x bash -c 'heavy-build cargo test'", QUIET),
    # Each command is judged alone.
    ("systemd-run --user ./bench\nheavy-build cargo test", NOTE),
    ("systemd-run --user heavy-build cargo test\nsystemd-run --user ./bench", NOTE),
    ("systemd-run --user --unit=x \\\n  heavy-build cargo test", QUIET),
]


def main():
    fails = 0
    for command, want in cases:
        payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": command}})
        out = subprocess.run(["bash", HOOK], input=payload, capture_output=True, text=True)
        got = "additionalContext" in out.stdout
        if got != want or out.returncode != 0:
            fails += 1
            print(f"FAIL note={got} want={want} rc={out.returncode}  {command!r}")
    print(f"{len(cases) - fails}/{len(cases)} correct")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
