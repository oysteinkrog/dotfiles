#!/usr/bin/env python3
"""Tests for session-refresh. No session is touched: python3 session-refresh.test.py"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import unittest
from unittest import mock

P = os.path.join(os.path.dirname(os.path.realpath(__file__)), "session-refresh")
L = importlib.machinery.SourceFileLoader("sr", P)
M = importlib.util.module_from_spec(importlib.util.spec_from_loader("sr", L))
L.exec_module(M)
NOW = 1_800_000_000
B = "─" * 60


def s(**k):
    return {**dict(sid="aaaa1111", now_sid="aaaa1111", double=False, waits=False, space="sp1", nofreeze=False, norefresh=False, hours=100, mb=900, refreshed=0, floor=0,
                   state="done", last=NOW - 600, typed=0, box=""), **k}


class Decide(unittest.TestCase):
    def why(self, hm=(12, 0), skips=(), manual=False, **k):
        return M.decide(s(**k), NOW, hm, list(skips), manual)

    def test_due_and_quiet(self):
        self.assertEqual(self.why(), "")
        self.assertEqual(self.why(mb=100), "")
        self.assertEqual(self.why(hours=7), "")

    def test_not_due(self):
        self.assertEqual(self.why(hours=47, mb=799), "not due")
        self.assertEqual(self.why(hours=5, mb=3000), "not due")

    def test_skip_list_always_wins(self):
        for m in (False, True):
            self.assertEqual(self.why(skips=["aaaa"], manual=m), "on the skip list")
            self.assertEqual(self.why(skips=["sp1"], manual=m), "on the skip list")
        self.assertEqual(self.why(space="sp12345", skips=["sp123"]), "on the skip list")
        self.assertEqual(self.why(skips=["bbbb", "sp2"]), "")

    def test_open_work(self):
        for st in ("working", "blocked", "error", "unknown"):
            self.assertIn("busy", self.why(state=st))
            self.assertIn("busy", self.why(state=st, manual=True))
        self.assertIn("just now", self.why(last=NOW - 60))
        self.assertIn("waits", self.why(waits=True))
        self.assertIn("waits", self.why(waits=True, manual=True))

    def test_the_person(self):
        self.assertIn("wrote", self.why(typed=NOW - 1000))
        self.assertIn("text", self.why(box="half a sent"))
        self.assertIn("text", self.why(box="half a sent", manual=True))
        self.assertIn("no input box", self.why(box=None))

    def test_labels_and_night(self):
        self.assertIn("label", self.why(nofreeze=True))
        self.assertEqual(self.why(nofreeze=True, manual=True), "")
        self.assertIn("label", self.why(norefresh=True, manual=True))
        for hm in ((22, 30), (23, 59), (0, 0), (7, 29)):
            self.assertEqual(self.why(hm=hm), "night")
        self.assertEqual(self.why(hm=(7, 30)), "")
        self.assertEqual(self.why(hm=(22, 29)), "")

    def test_no_loop(self):
        self.assertIn("short time", self.why(refreshed=NOW - 23 * 3600))
        self.assertEqual(self.why(refreshed=NOW - 25 * 3600), "")

    def test_other_conversation(self):
        for m in (False, True):
            self.assertIn("another", self.why(now_sid="cccc", manual=m))
            self.assertIn("another", self.why(now_sid="", manual=m))
            self.assertEqual(self.why(now_sid="cccc", skips=["cccc"], manual=m), "on the skip list")
            self.assertIn("two records", self.why(double=True, manual=m))

    def test_only_after_growth(self):
        old = NOW - 90 * 3600
        self.assertEqual(self.why(refreshed=old, floor=850, mb=1149), "not due")
        self.assertEqual(self.why(refreshed=old, floor=850, mb=1150), "")
        self.assertEqual(self.why(refreshed=old, floor=850, mb=1149, manual=True), "")

    def test_no_space(self):
        self.assertIn("no space", self.why(space=""))


class Screen(unittest.TestCase):
    def test_box(self):
        self.assertEqual(M.box_text(f"text\n{B} name ─\n❯ \n{B}\n bypass"), "")
        self.assertEqual(M.box_text(f"text\n{B}\n❯\u00a0hello there\n{B}"), "hello there")

    def test_text_on_a_later_line(self):
        self.assertEqual(M.box_text(f"{B}\n❯ \n  second\n  third\n{B}\n x"), "second third")
        self.assertEqual(M.box_text(f"{B}\n❯ \n  ─── draft\n{B}\n x"), "─── draft")
        self.assertIsNone(M.box_text(f"{B}\n❯ \n  no lower border"))

    def test_dialogs_are_no_box(self):
        self.assertIsNone(M.box_text("Do you want to?\n❯ 1. Yes\n  2. No"))
        self.assertIsNone(M.box_text(f"{B}\n❯ 1. Yes\n  2. No\n{B}"))
        self.assertIsNone(M.box_text("pick one\n❯ thing"))
        self.assertIsNone(M.box_text("$ ls"))


class Parse(unittest.TestCase):
    def test_both_shapes(self):
        self.assertEqual(M.parse('{\n "a": [\n 1\n ]\n}\n'), {"a": [1]})
        self.assertEqual(M.parse('note\n{"frozen":1}\n'), {"frozen": 1})
        with self.assertRaises(ValueError):
            M.parse("no json")


class Alarm(unittest.TestCase):
    def go(self, d, rc):
        """One `auto` run without a skip list or any other tool: only the look at the last run can work."""
        sent = []
        with mock.patch.multiple(M, STATE=d, run=lambda *a: (sent.append(a), (rc, "", ""))[1],
                                 skip_list=mock.Mock(side_effect=OSError("none"))), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(M.main(["auto"]), 1)
        return [a for a in sent if a[0] == "agent-inbox"]

    def test_an_interrupted_restart_is_told_until_it_arrives(self):
        for text in (json.dumps({"when": "w", "name": "lane one", "space": "sp1", "sid": "abc", "plan": {"cmd": "secret"}}), "{half"):
            with tempfile.TemporaryDirectory(dir="/var/tmp") as d:
                with open(f"{d}/pending.json", "w") as f:
                    f.write(text)
                first = self.go(d, 1)
                self.assertEqual(len(first), 1)
                self.assertIn("cut off", first[0][2])
                self.assertNotIn("secret", first[0][2])
                self.assertTrue(os.path.exists(f"{d}/pending.json"))
                self.assertEqual(len(self.go(d, 0)), 1)
                self.assertEqual(len(self.go(d, 0)), 0)
                self.assertTrue(os.path.exists(f"{d}/stopped"))

    def test_nothing_open_says_nothing(self):
        with tempfile.TemporaryDirectory(dir="/var/tmp") as d:
            self.assertEqual(self.go(d, 0), [])


class Files(unittest.TestCase):
    def line(self, text, kind="human", ts="2026-12-29T14:00:00.000Z"):
        return json.dumps({"timestamp": ts, "origin": {"kind": kind}, "message": {"content": text}}).encode()

    def test_typed(self):
        self.assertGreater(M.last_typed([self.line("please go on")]), 0)
        self.assertEqual(M.last_typed([self.line('<hc from="t1">x</hc>'), self.line("New inbox item for x"),
                                       self.line("New urgent inbox item (1)"), self.line("x", kind="agent"), b"{bad human"]), 0)

    def test_skip_file(self):
        with tempfile.NamedTemporaryFile("w", suffix=".skip", dir="/var/tmp") as f:
            f.write("# why\nabc # one\n\nsp9\n")
            f.flush()
            self.assertEqual(M.skip_list(f.name), ["abc", "sp9"])
        with tempfile.NamedTemporaryFile("w", suffix=".skip", dir="/var/tmp") as f:
            f.write("# only a comment\n\n")
            f.flush()
            with self.assertRaises(OSError):
                M.skip_list(f.name)
        for bad in ("/var/tmp/no-such-file.skip", "/var/tmp"):
            with self.assertRaises(OSError):
                M.skip_list(bad)

    def test_message_behind_a_large_result(self):
        big = json.dumps({"timestamp": "2026-12-29T13:55:00.000Z", "x": "y" * 900_000}).encode()
        with tempfile.NamedTemporaryFile("wb", dir="/var/tmp") as f:
            f.write(self.line("old", ts="2026-12-29T10:00:00.000Z") + b"\n")
            f.write(self.line("please go on", ts="2026-12-29T13:50:00.000Z") + b"\n" + big + b"\n")
            f.flush()
            got = M.last_typed(M.recent_lines(f.name, M.stamp("2026-12-29T13:30:00Z")))
        self.assertEqual(got, M.stamp("2026-12-29T13:50:00Z"))


if __name__ == "__main__":
    unittest.main()
