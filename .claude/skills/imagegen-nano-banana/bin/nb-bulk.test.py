#!/usr/bin/env python3
"""Tests for nb-bulk. Run: python3 nb-bulk.test.py

The google modules and the gcloud command are fakes, so there is no network and no paid call.
"""

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parent / "nb-bulk"
sys.dont_write_bytecode = True


def load():
    loader = importlib.machinery.SourceFileLoader("nb_bulk", str(SCRIPT))
    mod = importlib.util.module_from_spec(
        importlib.util.spec_from_loader("nb_bulk", loader)
    )
    loader.exec_module(mod)
    return mod


class FakeGoogle:
    """Stands in for google.genai: counts submitted batches and live calls."""

    def __init__(self):
        self.created = []
        self.live_calls = 0
        self.dest = types.SimpleNamespace(gcs_uri="gs://b/run/out")
        client = types.SimpleNamespace(
            batches=types.SimpleNamespace(create=self.create, get=self.get),
            models=types.SimpleNamespace(generate_content=self.generate),
        )
        ns = types.SimpleNamespace
        gtypes = types.ModuleType("google.genai.types")
        gtypes.CreateBatchJobConfig = gtypes.GenerateContentConfig = (
            gtypes.ImageConfig
        ) = lambda **k: ns(**k)
        genai = types.ModuleType("google.genai")
        genai.Client = lambda **k: client
        genai.types = gtypes
        google = types.ModuleType("google")
        google.genai = genai
        self.modules = {
            "google": google,
            "google.genai": genai,
            "google.genai.types": gtypes,
        }

    def create(self, **k):
        self.created.append(k)
        return types.SimpleNamespace(name=f"projects/p/jobs/{len(self.created)}")

    def get(self, name):
        return types.SimpleNamespace(
            state="JOB_STATE_SUCCEEDED", dest=self.dest, error="made-up error"
        )

    def generate(self, **k):
        self.live_calls += 1
        return types.SimpleNamespace(usage_metadata=None, candidates=[])


class NbBulk(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        self.google = FakeGoogle()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.out = self.dir / "out"
        self.jobs = self.dir / "jobs.jsonl"
        self.jobs.write_text(
            "".join(
                json.dumps({"key": f"k{i}", "prompt": "p"}) + "\n" for i in range(4)
            )
        )

    def gcloud(self, cmd, check):
        """`gcloud storage cp`. A download gives one result without an image, so its output stays missing."""
        if cmd[4] == "-r":
            (Path(cmd[-1]) / "predictions.jsonl").write_text(
                json.dumps({"key": "k0", "response": {}}) + "\n"
            )

    def run_mode(self, mode, *args):
        argv = ["nb-bulk", mode, str(self.jobs), str(self.out), *args]
        env = {"NB_VERTEX_PROJECT": "p", "NB_BATCH_BUCKET": "gs://b"}
        out = io.StringIO()
        with (
            mock.patch.object(sys, "argv", argv),
            mock.patch.dict(os.environ, env),
            mock.patch.dict(sys.modules, self.google.modules),
            mock.patch.object(self.mod.subprocess, "run", self.gcloud),
            contextlib.redirect_stdout(out),
        ):
            try:
                self.mod.main()
            except SystemExit as e:
                return e.code, out.getvalue()
        return 0, out.getvalue()

    def test_second_batch_is_refused_until_fetch(self):
        self.assertEqual(self.run_mode("batch", "--run", "r1")[0], 0)
        code, _ = self.run_mode("batch", "--run", "r2")
        self.assertEqual(len(self.google.created), 1)
        self.assertIn("refused", str(code))
        self.assertIn("--job projects/p/jobs/1", str(code))
        self.assertEqual(self.run_mode("fetch", "--job", "projects/p/jobs/1")[0], 0)
        self.assertEqual(self.run_mode("batch", "--run", "r3")[0], 0)
        self.assertEqual(len(self.google.created), 2)

    def test_job_that_ended_without_output_frees_the_folder(self):
        self.run_mode("batch", "--run", "r1")
        self.google.dest = None
        self.assertIn(
            "no output", str(self.run_mode("fetch", "--job", "projects/p/jobs/1")[0])
        )
        self.assertEqual(self.run_mode("batch", "--run", "r2")[0], 0)

    def test_record_from_before_the_fetched_key(self):
        self.out.mkdir()
        rec = {
            "job": "old",
            "run": "r0",
            "bucket": "b",
            "model": "gemini-nano-banana-3",
            "n": 4,
            "jobs_file": "j",
        }
        (self.out / "r0.batch.json").write_text(json.dumps(rec))
        self.assertIn("refused", str(self.run_mode("batch")[0]))
        (self.out / "ledger.jsonl").write_text(
            json.dumps({"job": "old", "cost_usd": 0.1}) + "\n"
        )
        self.assertEqual(self.run_mode("batch")[0], 0)

    def test_unfetched_batch_counts_in_the_live_cap(self):
        # 4 images at half of 0.045 is 0.09, and one live image counts 0.045.
        self.run_mode("batch", "--run", "r1")
        code, out = self.run_mode("live", "--cap", "0.1")
        self.assertEqual((code, self.google.live_calls), (1, 0))
        self.assertIn("STOP cap", out)
        self.assertEqual(self.run_mode("live", "--cap", "0.2")[0], 0)
        self.assertEqual(self.google.live_calls, 4)


if __name__ == "__main__":
    unittest.main()
