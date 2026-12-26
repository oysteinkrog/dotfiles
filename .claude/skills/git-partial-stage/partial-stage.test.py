#!/usr/bin/env python3
"""Tests for partial-stage.py with real git in a throwaway repo. Run: python3 partial-stage.test.py"""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "partial-stage.py"
ENV = {
    **os.environ,
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_AUTHOR_NAME": "test",
    "GIT_AUTHOR_EMAIL": "test@example.invalid",
    "GIT_COMMITTER_NAME": "test",
    "GIT_COMMITTER_EMAIL": "test@example.invalid",
}


class PartialStage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.git("init", "-q")
        self.write("a b c d e f g")
        self.git("add", "f.txt")
        self.git("commit", "-qm", "init")

    def git(self, *args):
        return subprocess.run(
            ["git", *args],
            cwd=self.dir,
            env=ENV,
            check=True,
            capture_output=True,
            text=True,
        ).stdout

    def write(self, words):
        (self.dir / "f.txt").write_text("\n".join(words.split()) + "\n")

    def index(self):
        return " ".join(self.git("show", ":f.txt").split())

    def tool(self, *args):
        r = subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            cwd=self.dir,
            env=ENV,
            capture_output=True,
            text=True,
        )
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_unstage_one_of_three_groups_in_a_hunk(self):
        # Group 1 changes a line, group 2 adds two lines, group 3 deletes one.
        for group, left in [
            ("1", "a b c X Y d e g"),
            ("2", "a B c d e g"),
            ("3", "a B c X Y d e f g"),
            ("1,3", "a b c X Y d e f g"),
        ]:
            with self.subTest(group):
                self.write("a B c X Y d e g")
                self.git("add", "f.txt")
                self.tool("unstage", "f.txt", "--groups", group)
                self.assertEqual(self.index(), left)

    def test_stage_one_group_still_works(self):
        self.write("a B c X Y d e g")
        self.tool("stage", "f.txt", "--groups", "2")
        self.assertEqual(self.index(), "a b c X Y d e f g")


if __name__ == "__main__":
    unittest.main()
