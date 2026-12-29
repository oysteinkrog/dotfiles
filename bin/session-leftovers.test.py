#!/usr/bin/env python3
"""Tests for session-leftovers: python3 session-leftovers.test.py"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import unittest
from unittest import mock

P = os.path.join(os.path.dirname(os.path.realpath(__file__)), "session-leftovers")
L = importlib.machinery.SourceFileLoader("sl", P)
M = importlib.util.module_from_spec(importlib.util.spec_from_loader("sl", L))
L.exec_module(M)
KEY = "sk-made-up-key"


def proc(ppid, *argv, comm=None):
    return {"ppid": ppid, "start": "100", "argv": list(argv), "comm": comm or os.path.basename(argv[0])}


PROCS = {1: proc(0, "systemd"), 10: proc(1, "/usr/bin/tail", "-F", KEY), 11: proc(10, "grep", KEY), 20: proc(1, "ssh", "-N", "x"),
         30: proc(5, "zsh", "-c", KEY), 31: proc(30, "sleep", "9"), 40: proc(1, "tail", "-F", "z"), 50: proc(1, "young")}
ENV = {10: {"CLAUDE_CODE_SESSION_ID": "s1", "HC_TERMINAL_ID": "t1"}, 20: {"CLAUDE_CODE_SESSION_ID": "gone"},
       40: {"CLAUDE_CODE_SESSION_ID": "held", "HC_TERMINAL_ID": "t9"}, 50: {"CLAUDE_CODE_SESSION_ID": "s1"}}


class Leftovers(unittest.TestCase):
    def go(self, cmd, state, skips=("held",), sessions=None):
        sent = []

        def run(*a):
            sent.append(a)
            return 0, "{}", ""

        PROCS[50]["young"] = True
        out = io.StringIO()
        with mock.patch.multiple(M, STATE=state, env_of=lambda p: ENV.get(p, {}), hours=lambda x: 1 if x.get("young") else 99,
                                 space_of=lambda t: {"t9": "sp9"}.get(t, "sp1"),
                                 live_sessions=lambda p, s: sessions or {"s1": ("lane one", 5)}), \
                mock.patch.multiple(M.SR, run=run, skip_list=lambda: list(skips)), \
                mock.patch.multiple(M.BG, read_procs=lambda: PROCS,
                                    report=lambda p, s: {"waiters": [{"pid": 30, "start": "100"}], "real": []}), \
                mock.patch.object(M.shutil, "which", lambda c: c), contextlib.redirect_stdout(out):
            self.assertEqual(M.main([cmd]), 0)
        return sent, out.getvalue()

    def test_asks_once_and_keeps_arguments_out(self):
        with tempfile.TemporaryDirectory(dir="/var/tmp") as d:
            sent, out = self.go("run", d)
            self.assertEqual([a[:2] for a in sent], [("agent-inbox", "lane one")])
            for part in ("pid 10, 99 hours: tail, grep", "pid 30, 99 hours: zsh, sleep"):
                self.assertIn(part, sent[0][2])
            for no in ("pid 20", "pid 40", "pid 50"):
                self.assertNotIn(no, sent[0][2])
            with open(f"{d}/log.jsonl") as f:
                row = json.loads(f.read())
            self.assertEqual((row["old"], row["asked"], [i["pid"] for i in row["nobody"]]), (3, {"lane one": 2}, [20]))
            everything = str(sent) + out + json.dumps(row)
            self.assertNotIn(KEY, everything)
            self.assertEqual(os.stat(f"{d}/log.jsonl").st_mode & 0o77, 0)
            self.assertEqual(self.go("run", d)[0], [])

    def test_scan_sends_and_writes_nothing(self):
        with tempfile.TemporaryDirectory(dir="/var/tmp") as d:
            sent, out = self.go("scan", d)
            self.assertEqual((sent, os.listdir(d)), ([], []))
            self.assertIn("pid 20", out)
            self.assertNotIn(KEY, out)

    def test_a_tree_with_a_claude_in_it_is_not_shown(self):
        with tempfile.TemporaryDirectory(dir="/var/tmp") as d, mock.patch.object(M.BG, "SESSIONS", d):
            open(f"{d}/11.json", "w").close()
            self.assertNotIn("pid 10", self.go("scan", d)[1])

    def test_a_skipped_space_is_not_shown(self):
        with tempfile.TemporaryDirectory(dir="/var/tmp") as d:
            self.assertNotIn("pid 40", self.go("scan", d, skips=("sp9",))[1])
            self.assertIn("pid 40", self.go("scan", d, skips=("other",))[1])

    def test_at_most_twelve_and_the_rest_later(self):
        many = {**PROCS, **{100 + n: proc(1, "tail") for n in range(15)}}
        env = {**ENV, **{100 + n: ENV[10] for n in range(15)}}
        with tempfile.TemporaryDirectory(dir="/var/tmp") as d, mock.patch.dict(PROCS, many), mock.patch.dict(ENV, env):
            self.assertEqual(self.go("run", d)[0][0][2].count("- pid"), 12)
            self.assertEqual(self.go("run", d)[0][0][2].count("- pid"), 5)

    def test_no_skip_list_does_nothing(self):
        with mock.patch.object(M.SR, "skip_list", mock.Mock(side_effect=OSError("x"))), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(M.main(["run"]), 1)

    def test_it_can_not_stop_anything(self):
        with open(P) as f:
            text = f.read()
        for word in ("import signal", "os.kill", "pidfd", "import subprocess"):
            self.assertNotIn(word, text)


if __name__ == "__main__":
    unittest.main()
