"""Voiceprint library: CAM++ speaker embeddings (from senko) keyed by person name.

Each embedding has a domain: "call" (from call audio, near the speaker's own mic) or
"room" (from the phone on a table, far from everyone). The two sound different
enough that a room recording is matched against room prints first.
"""

from __future__ import annotations

import json

import numpy as np

from . import config

MAX_PER_PERSON = 30


def _path():
    return config.root() / "voices.json"


def load() -> dict[str, dict]:
    p = _path()
    return json.loads(p.read_text()) if p.exists() else {}


def save(lib: dict[str, dict]) -> None:
    p = _path()
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(lib, ensure_ascii=False))
    tmp.replace(p)


def _unit(v) -> np.ndarray:
    v = np.asarray(v, dtype=np.float32)
    return v / (np.linalg.norm(v) + 1e-9)


def domains(person: dict) -> list[str]:
    """The domain of each embedding. Prints saved before domains existed are calls."""
    d = person.get("domains") or []
    return d + ["call"] * (len(person["embeddings"]) - len(d))


def enroll(name: str, embedding, session: str, domain: str = "call") -> None:
    lib = load()
    person = lib.setdefault(name, {"embeddings": [], "sessions": []})
    person["domains"] = domains(person)
    person["embeddings"].append([round(float(x), 5) for x in _unit(embedding)])
    person["sessions"].append(session)
    person["domains"].append(domain)
    # Keep the newest MAX_PER_PERSON of each domain, so room prints never push out
    # call prints or the other way round.
    keep = []
    for dom in set(person["domains"]):
        idx = [i for i, x in enumerate(person["domains"]) if x == dom]
        keep += idx[-MAX_PER_PERSON:]
    keep.sort()
    for key in ("embeddings", "sessions", "domains"):
        person[key] = [person[key][i] for i in keep]
    save(lib)


def match(
    embedding,
    exclude: set[str] | frozenset[str] = frozenset(),
    domain: str | None = None,
) -> tuple[str | None, float, float]:
    """Best name for an embedding: (name or None, score, margin over the runner-up).

    With `domain`, only that domain's prints count, and people without any are skipped.
    """
    cfg = config.load()
    e = _unit(embedding)
    scores = []
    for name, person in load().items():
        embs = [
            x
            for x, dom in zip(person["embeddings"], domains(person))
            if domain is None or dom == domain
        ]
        if name in exclude or not embs:
            continue
        centroid = _unit(np.mean([_unit(x) for x in embs], axis=0))
        scores.append((float(e @ centroid), name))
    if not scores:
        return None, 0.0, 0.0
    scores.sort(reverse=True)
    best, name = scores[0]
    margin = best - (scores[1][0] if len(scores) > 1 else 0.0)
    if best >= cfg["voice_threshold"] and margin >= cfg["voice_margin"]:
        return name, best, margin
    return None, best, margin


def match_room(
    embedding, exclude: set[str] | frozenset[str] = frozenset()
) -> tuple[str | None, float, float, str]:
    """Name for a cluster from a room recording: room prints first, then call prints.

    Returns (name or None, score, margin, the domain that matched).
    """
    name, score, margin = match(embedding, exclude, "room")
    if name:
        return name, score, margin, "room"
    name, score, margin = match(embedding, exclude, "call")
    return name, score, margin, "call"
