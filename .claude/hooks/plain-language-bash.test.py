#!/usr/bin/env python3
"""Tests for the shell part of the plain-language hook. Run: python3 plain-language-bash.test.py

Which text of a shell command counts as the commit message or the pull request body? Only the
function from_bash is called, on text. The last cases run the wrapper on harmless payloads.
"""

import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SRC = HERE.parent / "skills/plain-language/hooks/plain-language-detect.py"
spec = importlib.util.spec_from_file_location("plain_language_detect", SRC)
detect = importlib.util.module_from_spec(spec)
spec.loader.exec_module(detect)

BODY = "This change moves the window list into its own file so that the start is faster and easier to test on both of the office machines."
OTHER = "\n".join(f"value_{i} = compute(first, second, third, fourth)" for i in range(8))


def main():
    fails = []

    def check(name, command, want):
        """WANT is a part of the text that must be found, or None for no text."""
        got = detect.from_bash(command)
        text = got[0] if got else None
        good = text is None if want is None else bool(text) and want in text
        if not good:
            fails.append(f"{name}: got {text!r:.80}")

    check("message", f'git commit -m "{BODY}" -- a.py', BODY)
    check("two messages", f'git commit -m "short" -m "{BODY}" -- a.py', BODY)
    check("heredoc message", f"git commit -F - <<'EOF'\nfix: x\n\n{BODY}\nEOF", BODY)
    check("cat heredoc", f"git commit -m \"$(cat <<'EOF'\nfix: x\n\n{BODY}\nEOF\n)\"", BODY)
    check("pull request body", f'gh pr create --title x --body "{BODY}"', BODY)
    check("after a cd", f'cd /x && git commit -m "{BODY}" && git status', BODY)
    # Found by reading, 2026-12-25: a later command was read as the message.
    check("later heredoc", f"git commit -m \"fix typo\" -- a.py && python3 - <<'EOF'\n{OTHER}\nEOF", None)
    check("later line", f"git commit -m \"fix typo\" -- a.py\ncat > x.py <<'EOF'\n{OTHER}\nEOF", None)
    with tempfile.TemporaryDirectory(dir="/var/tmp") as folder:
        path = Path(folder, "data.txt")
        path.write_text(OTHER)
        check("later --file", f'git commit -m "fix typo" -- a.py && tool --file {path}', None)

        # The wrapper stops before any python when the command names no git, gh or gog.
        Path(folder, "hooks").mkdir()
        wrapper = Path(folder, "hooks/plain-language-guard.sh")
        wrapper.write_text((HERE / "plain-language-guard.sh").read_text())
        marker = Path(folder, "ran")
        inner = Path(folder, "skills/plain-language/hooks")
        inner.mkdir(parents=True)
        (inner / "plain-language-project-has-own.py").write_text("raise SystemExit(1)\n")
        (inner / "plain-language-guard.sh").write_text(f"touch {marker}\n")
        for command, runs in (("ls -la /x", False), ("git commit -m x", True)):
            marker.unlink(missing_ok=True)
            payload = json.dumps({"tool_name": "Bash", "cwd": "/x", "tool_input": {"command": command}})
            subprocess.run(["bash", str(wrapper)], input=payload, text=True, check=False)
            if marker.exists() != runs:
                fails.append(f"wrapper for {command!r}: ran={marker.exists()} want={runs}")
        marker.unlink(missing_ok=True)
        payload = json.dumps({"tool_name": "Write", "cwd": "/x", "tool_input": {"content": "a"}})
        subprocess.run(["bash", str(wrapper)], input=payload, text=True, check=False)
        if not marker.exists():
            fails.append("wrapper: a Write call must still reach the gate")

    for line in fails:
        print("FAIL", line)
    print(f"{12 - len(fails)}/12 correct")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
