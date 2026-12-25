#!/usr/bin/env python3
"""Tests for the last step of the pre-commit hook. Run: python3 pre-commit.test.py

Makes a throwaway git repo under /var/tmp with only this hook in it, stages half of a file and
commits. The hook may report whitespace. It may not change a file or stage anything.
"""

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HOOK = Path(__file__).with_name("pre-commit")


def main():
    fails = []
    with tempfile.TemporaryDirectory(dir="/var/tmp") as tmp:
        repo, hooks, home = Path(tmp, "repo"), Path(tmp, "hooks"), Path(tmp, "home")
        for folder in (repo, hooks, home):
            folder.mkdir()
        shutil.copy(HOOK, hooks / "pre-commit")
        (hooks / "pre-commit").chmod(0o755)
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env |= {"HOME": str(home), "GIT_CONFIG_NOSYSTEM": "1"}

        def git(*args, **kw):
            return subprocess.run(
                ["git", "-c", f"core.hooksPath={hooks}", "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                cwd=repo, env=env, capture_output=True, text=True, check=False, **kw,
            )

        git("init", "-q")
        file = repo / "a.txt"
        file.write_text("one\n")
        git("add", "a.txt")
        first = git("commit", "-q", "-m", "first")
        if first.returncode:
            fails.append(f"the first commit failed: {first.stderr[:200]}")

        # Staged: a line with a space at its end. In the file only: one more line.
        file.write_text("one\nstaged \n")
        git("add", "a.txt")
        file.write_text("one\nstaged \nnot staged\n")
        second = git("commit", "-q", "-m", "second")
        if second.returncode:
            fails.append(f"whitespace must not stop a commit: {second.stderr[:200]}")
        committed = git("show", "HEAD:a.txt").stdout
        if "not staged" in committed:
            fails.append("a line that nobody staged is in the commit")
        if committed != "one\nstaged \n":
            fails.append("the commit is not what was staged")
        if file.read_text() != "one\nstaged \nnot staged\n":
            fails.append("the hook changed the working file")
        if "a.txt:2" not in second.stderr:
            fails.append("the whitespace was not reported")

        # The first check of the hook still stops a commit.
        file.write_text("DO NOT" + " COMMIT\n")
        git("add", "a.txt")
        if git("commit", "-q", "-m", "third").returncode == 0:
            fails.append("the marker text did not stop the commit")

    for line in fails:
        print("FAIL", line)
    print("failed" if fails else "all correct")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
