#!/usr/bin/env python3
"""Tests for endless-wait-note.py: python3 endless-wait-note.test.py"""
import json
import os
import subprocess
import sys
import time
import unittest

HOOK = os.path.join(os.path.dirname(os.path.realpath(__file__)), "endless-wait-note.py")


def note(cmd, tool="Bash", raw=None, **inp):
    if tool == "Bash":
        inp.setdefault("run_in_background", True)
    data = raw if raw is not None else json.dumps({"tool_name": tool, "tool_input": {"command": cmd, **inp}})
    r = subprocess.run([sys.executable, HOOK], input=data, capture_output=True, text=True)
    assert r.returncode == 0 and not r.stderr, r
    return "no time limit" in r.stdout


class Note(unittest.TestCase):
    def test_endless(self):
        for c in (
            "until [ -s /x/1.exit ]; do sleep 5; done; cat /x/1.log",
            'until grep -qE "Failed!|Passed!" /x/out; do sleep 3; done',
            "until ! pgrep -f an.py >/dev/null; do sleep 3; done",
            "while :; do gh pr view 1 --json state; sleep 60; done",
            "cd /x && while true; do date; sleep 9; done",
            "tail -n +1 -F /x/job.log | grep --line-buffered done",
            "tail -f /x/job.log",
            "gh pr checks 20883 --watch --interval 60",
            "bash -c 'until [ -e /x ]; do sleep 1; done'",
        ):
            self.assertTrue(note(c), c)

    def test_with_a_limit(self):
        for c in (
            "timeout 2h bash -c 'until [ -e /x ]; do sleep 1; done'",
            "for i in $(seq 1 90); do sleep 10; done",
            'e=$(date -d "18:00" +%s); while [ $(date +%s) -lt $e ]; do sleep 9; done',
            "n=0; until [ -e /x ] || [ $n -ge 60 ]; do n=$((n+1)); sleep 5; done",
            "timeout 600 tail -f /x",
        ):
            self.assertFalse(note(c), c)

    def test_no_wait(self):
        for c in (
            "cargo test",
            "sleep 600; cat /x",
            "cat /x | while read -r l; do echo $l; done",
            "tail -n 50 /x/job.log",
            "dotnet build | tail -20\nrm -rf /x/tmp",
            "claude -p 'wait until the tests pass, then do it while you can'",
            "# wait until it is up\ncargo build",
            "python3 -c 'while queue: process(queue.pop())'",
            "grep 'while ' source.c",
            "dotnet watch run",
            "cargo watch -x test",
            "gh pr checks 20883",
            "while ((i < 10)); do sleep 1; ((i++)); done",
            "timeout 1h tail -F /x/log",
            "tail -F /x/log --pid=4321",
            "until [ -e /x ]; do sleep 1; done # noqa: endless-wait",
        ):
            self.assertFalse(note(c), c)

    def test_a_limit_inside_the_loop_is_none(self):
        self.assertTrue(note("while true; do timeout 10 curl example.org; sleep 60; done"))

    def test_only_in_the_background(self):
        c = "until [ -e /x ]; do sleep 1; done"
        self.assertFalse(note(c, run_in_background=False))
        self.assertFalse(note(c, tool="Monitor", timeout_ms=60000))
        self.assertTrue(note(c, tool="Monitor", persistent=True))
        self.assertFalse(note(c, tool="Write"))

    def test_a_long_command_is_quick(self):
        t = time.time()
        note("echo '" + "tail while until " * 20_000 + "'")
        self.assertLess(time.time() - t, 2)

    def test_bad_input_is_silent(self):
        self.assertFalse(note("", raw="not json"))
        self.assertFalse(note("", raw="[]"))


if __name__ == "__main__":
    unittest.main()
