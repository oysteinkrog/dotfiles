"""Room recordings: track loading, naming clusters from voiceprints, the transcript.

No models. Voiceprints are made-up unit vectors in a temp meetings folder.
"""

from __future__ import annotations

import json

import numpy as np
import pytest

from meetrec import process, voices

DIM = 8


def vec(i: int, noise: float = 0.0, seed: int = 0) -> np.ndarray:
    v = np.zeros(DIM, np.float32)
    v[i] = 1.0
    if noise:
        v += np.random.default_rng(seed).normal(0, noise, DIM).astype(np.float32)
    return v / np.linalg.norm(v)


@pytest.fixture
def root(tmp_path, monkeypatch):
    monkeypatch.setenv("MEETREC_ROOT", str(tmp_path))
    return tmp_path


def test_load_tracks_places_room_segments_on_one_clock(root):
    d = root / "rec"
    d.mkdir()
    for seg, off, val in ((0, 0.0, 1000), (1, 2.0, 2000)):
        np.full(process.RATE, val, "<i2").tofile(d / f"room-{seg}-0.pcm")
        (d / f"room-{seg}-0.json").write_text(
            json.dumps({"role": "room", "node": seg, "offset_s": off, "rate": 16000})
        )
    assert process.is_room(d)
    room = process.load_tracks(d)["room"]
    assert len(room) == 3 * process.RATE
    assert room[process.RATE + 10] == 0  # the gap stays silent
    assert room[2 * process.RATE + 10] == pytest.approx(2000 / 32768)


def test_room_clusters_get_names_once_and_numbers_by_first_turn(root):
    voices.enroll("Ada", vec(0), "s1", "room")
    voices.enroll("Bo", vec(1), "s1", "call")
    segs = [
        {"start": 0.0, "end": 2.0, "speaker": "x"},  # unknown, speaks first
        {"start": 3.0, "end": 5.0, "speaker": "a"},
        {"start": 6.0, "end": 8.0, "speaker": "a2"},  # also sounds like Ada, less so
        {"start": 9.0, "end": 9.5, "speaker": "b"},
        {"start": 10.0, "end": 11.0, "speaker": "y"},
    ]
    centroids = {
        "x": vec(5),
        "a": vec(0, 0.05, 1),
        "a2": vec(0, 0.3, 2),
        "b": vec(1, 0.05, 3),
        "y": vec(6),
    }
    names = process.name_room_clusters(segs, centroids)
    assert names["a"]["name"] == "Ada" and "room audio" in names["a"]["how"]
    assert names["b"]["name"] == "Bo" and "call audio" in names["b"]["how"]
    # Ada is taken, so the weaker Ada-like cluster stays unknown.
    assert names["a2"]["name"] is None
    labels = {c: names[c].get("label") for c in ("x", "a2", "y")}
    assert labels == {"x": "S1", "a2": "S2", "y": "S3"}


def test_enroll_keeps_domains_apart(root, monkeypatch):
    monkeypatch.setattr(voices, "MAX_PER_PERSON", 2)
    for i in range(3):
        voices.enroll("Ada", vec(0), f"call{i}", "call")
    voices.enroll("Ada", vec(1), "room0", "room")
    p = voices.load()["Ada"]
    assert voices.domains(p) == ["call", "call", "room"]
    assert p["sessions"] == ["call1", "call2", "room0"]
    assert voices.match(vec(1), domain="room")[0] == "Ada"


def test_room_transcript_names_and_numbers_speakers(root):
    out = root / "out"
    out.mkdir()
    session = {
        "heading": "Room meeting - Budget, 2026-12-07 10:00",
        "date": "2026-12-07 10:00",
        "app": "room",
        "mode": "room",
        "duration": 65,
        "main_lang": "no",
        "clusters": {
            "0": {"name": "Ada", "how": "voiceprint"},
            "1": {"name": None, "how": "unknown", "label": "S1"},
            "2": {"name": None, "how": "unknown", "label": "S2"},
        },
        "turns": [
            {
                "start": 0,
                "end": 3,
                "track": "room",
                "speaker": "1",
                "text": "Hei.",
                "lang": "no",
            },
            {
                "start": 4,
                "end": 6,
                "track": "room",
                "speaker": "0",
                "text": "Hallo.",
                "lang": "no",
            },
            {
                "start": 7,
                "end": 9,
                "track": "room",
                "speaker": "2",
                "text": "OK.",
                "lang": "no",
            },
        ],
    }
    (out / "session.json").write_text(json.dumps(session))
    process.write_transcript(out)
    text = (out / "transcript.md").read_text()
    assert "- Speakers: Ada, Speaker 1, Speaker 2" in text
    assert "**[00:00] Speaker 1:** Hei." in text
    assert "**[00:04] Ada:** Hallo." in text
    assert 'S1="Full Name"' in text

    process.relabel(out, {"Speaker 2": "Bo"}, frozenset({"Speaker 2"}))
    assert "**[00:07] Bo:** OK." in (out / "transcript.md").read_text()
