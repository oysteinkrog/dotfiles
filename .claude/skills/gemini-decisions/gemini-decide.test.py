#!/usr/bin/env python3
"""Tests for gemini-decide. Run: python3 gemini-decide.test.py

urlopen is replaced by a fake that records the request, so there is no network.
"""

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parent / "gemini-decide"
sys.dont_write_bytecode = True


def load():
    loader = importlib.machinery.SourceFileLoader("gemini_decide", str(SCRIPT))
    mod = importlib.util.module_from_spec(
        importlib.util.spec_from_loader("gemini_decide", loader)
    )
    loader.exec_module(mod)
    return mod


class GeminiDecide(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def run_with(self, *files):
        """(exit value, list of request bodies)"""
        sent = []

        def urlopen(req, timeout=None):
            sent.append(json.loads(req.data))
            return io.BytesIO(b'{"answers": {}}')

        paths = []
        for name, data in files:
            (self.dir / name).write_bytes(data)
            paths.append(str(self.dir / name))
        argv = [
            "gemini-decide",
            "--q",
            '{"a":{"type":"noul","instructions":"?"}}',
            "--file",
            *paths,
        ]
        code = 0
        with (
            mock.patch.object(sys, "argv", argv),
            mock.patch.dict(
                os.environ, {"GEMINI_API_KEY": "made-up", "GEMINI_DECIDE_LOG": ""}
            ),
            mock.patch.object(self.mod.urllib.request, "urlopen", urlopen),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            try:
                self.mod.main()
            except SystemExit as e:
                code = e.code
        return code, sent

    def test_other_files_are_refused_before_any_call(self):
        for name, data in [
            ("a.pdf", b"%PDF-1.7\nonly ascii here\n"),
            ("b.pdf", b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n"),
            ("c.mp3", b"ID3\x04\x00\x00\xff\xfb\x90"),
            ("d.mp4", b"\x00\x00\x00\x18ftypmp42"),
            ("no-extension", b"\x80\x81\x82"),
        ]:
            with self.subTest(name):
                code, sent = self.run_with(("ok.txt", b"text"), (name, data))
                self.assertEqual(sent, [])
                self.assertIn(name, str(code))

    def test_text_and_images_go_through(self):
        code, sent = self.run_with(
            ("a.txt", "blåbær".encode()),
            ("b.ts", b"let x = 1;"),
            ("c.png", b"\x89PNG\r\n"),
        )
        self.assertEqual(code, 0)
        blocks = sent[0]["input"]
        self.assertEqual([b["type"] for b in blocks], ["text", "text", "image"])
        self.assertEqual(blocks[0]["text"], "blåbær")


if __name__ == "__main__":
    unittest.main()
