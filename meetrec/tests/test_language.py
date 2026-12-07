"""Language choice per piece of speech in transcribe_turns.

No models: speech_pieces and the Asr are fakes. Each piece gets a language guess, a
confidence and a length, and the tests check which language each run is
transcribed in.
"""

from __future__ import annotations

from typing import Any

import numpy as np
import pytest

from meetrec import process

RATE = process.RATE
OTHER_LEN = 10 * RATE  # turns that set the meeting's main language


class FakeAsr:
    def __init__(self, guesses: dict[int, tuple[str, float]], others: list[str]):
        self.guesses = guesses  # piece length in samples -> (lang, confidence)
        self.others = iter(others)
        self.calls: list[str] = []

    def language(self, audio):
        if len(audio) == OTHER_LEN:
            return next(self.others), 0.99, 1.0
        lang, conf = self.guesses[len(audio)]
        return lang, conf, 1.0

    def transcribe(self, audio, lang, prompt):
        self.calls.append(lang)
        return f"[{lang}]"


def run(monkeypatch, pieces, others=(), force=None) -> tuple[dict[str, Any], list[str]]:
    """pieces: (seconds, lang, conf) for one turn by speaker A. Lengths must differ."""
    layout, start = [], 0
    for secs, _, _ in pieces:
        n = int(secs * RATE)
        layout.append([start, start + n, None])
        start += n + RATE  # one second of pause between pieces
    guesses = {int(s * RATE): (lang, conf) for s, lang, conf in pieces}
    turns = [{"speaker": "A", "track": "others", "start": 0.0, "end": start / RATE}]
    turns += [
        {"speaker": f"B{i}", "track": "others", "start": 0.0, "end": 10.0}
        for i in range(len(others))
    ]

    def fake_pieces(audio):
        if len(audio) == OTHER_LEN:
            return [[0, OTHER_LEN, None]]
        return [list(p) for p in layout]

    monkeypatch.setattr(process, "speech_pieces", fake_pieces)
    asr = FakeAsr(guesses, list(others))
    audio = np.zeros(max(start, OTHER_LEN), dtype=np.float32)
    process.transcribe_turns(turns, audio, audio, asr, "", force)  # ty: ignore[invalid-argument-type]
    return turns[0], asr.calls


def test_unsure_english_piece_stays_norwegian(monkeypatch):
    # The 2026-11-16 case: an all-Norwegian Meet, a piece Whisper calls English at 0.7.
    t, _ = run(monkeypatch, [(3.0, "no", 0.95), (2.5, "en", 0.7)], ["no", "no"])
    assert t["langs"] == ["no"]


def test_short_english_piece_stays_norwegian(monkeypatch):
    t, _ = run(monkeypatch, [(3.0, "no", 0.95), (1.5, "en", 0.99)], ["no", "no"])
    assert t["langs"] == ["no"]


def test_long_sure_english_piece_switches(monkeypatch):
    t, _ = run(monkeypatch, [(3.0, "no", 0.95), (4.0, "en", 0.97)], ["no", "no"])
    assert t["langs"] == ["en", "no"]


def test_english_meeting_keeps_english(monkeypatch):
    t, _ = run(monkeypatch, [(3.0, "en", 0.95), (2.5, "no", 0.7)], ["en", "en"])
    assert t["langs"] == ["en"]


def test_force_skips_detection(monkeypatch):
    t, calls = run(monkeypatch, [(3.0, "en", 0.99), (4.0, "en", 0.99)], force="no")
    assert calls == ["no"]
    assert t["lang"] == "no"


@pytest.mark.parametrize("lang", ["no", "en"])
def test_force_sets_lang(monkeypatch, lang):
    t, _ = run(monkeypatch, [(3.0, "no", 0.5)], force=lang)
    assert t["langs"] == [lang]
