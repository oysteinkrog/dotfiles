#!/usr/bin/env python3
"""Checks the inline dependencies of asr_fw.py. Installs nothing and runs no model.

Run: python3 asr_fw.test.py
"""

import re
import tomllib
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "asr_fw.py"


class Dependencies(unittest.TestCase):
    def test_pyav_is_pinned(self):
        block = re.search(
            r"^# /// script\n(.*?)^# ///$", SCRIPT.read_text(), re.M | re.S
        ).group(1)
        meta = tomllib.loads(re.sub(r"^# ?", "", block, flags=re.M))
        self.assertIn("av<14", meta["dependencies"])
        self.assertTrue(
            any(d.startswith("faster-whisper") for d in meta["dependencies"])
        )


if __name__ == "__main__":
    unittest.main()
