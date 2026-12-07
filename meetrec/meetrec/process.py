"""Turn a finished recording into a named, timestamped transcript.

Steps: rebuild the two aligned tracks, find my turns on the mic track, diarize
the others track with senko, name each cluster from Meet speaker events and the
voiceprint library, pick English or Norwegian per turn, transcribe, write files.
"""

from __future__ import annotations

import json
import logging
import re
import shutil
import socket
import subprocess
import time
from pathlib import Path

import numpy as np
import soundfile as sf

from . import apps, config, voices

log = logging.getLogger("meetrec.process")

RATE = 16000
EN_MODEL = "large-v3-turbo"
NO_MODEL_REPO = "NbAiLab/nb-whisper-large"
NORWEGIANISH = {"no", "nn", "sv", "da"}
# Phrases Whisper invents on silence or noise, mostly from subtitle training data.
HALLUCINATIONS = re.compile(
    r"^(teksting av|undertekster av|takk for (at du så|meg|nå)|thanks? (you )?for watching|"
    r"subtitles by|\.+$|you$)",
    re.IGNORECASE,
)


# Tracks ---------------------------------------------------------------------------
def to_rate(audio: np.ndarray, rate: int) -> np.ndarray:
    """Resample to the 16 kHz the models use. Recordings are captured at 48 kHz."""
    if rate == RATE:
        return audio
    from math import gcd

    from scipy.signal import resample_poly

    g = gcd(RATE, rate)
    return resample_poly(audio, RATE // g, rate // g).astype(np.float32)


def archive_raw(d: Path, out: Path) -> None:
    """Keep everything the recorder wrote, so the pipeline can be rerun or improved later.

    Each stream's raw PCM becomes a lossless FLAC at its capture rate. The metadata,
    Meet events and live transcript are copied as they are.
    """
    raw = out / "raw"
    raw.mkdir(exist_ok=True)
    for f in d.iterdir():
        if f.suffix == ".pcm":
            meta = json.loads(f.with_suffix(".json").read_text())
            audio = np.fromfile(f, dtype="<i2")
            sf.write(raw / f"{f.stem}.flac", audio, meta.get("rate", RATE), "PCM_16")
        elif f.is_file():
            shutil.copy2(f, raw / f.name)


def pipeline_info(gain: float) -> dict:
    """What produced this transcript, so results from different versions can be compared."""
    src = Path(__file__).resolve().parent
    git = ["git", "-C", str(src)]
    commit = subprocess.run(
        [*git, "rev-parse", "--short", "HEAD"], capture_output=True, text=True
    ).stdout.strip()
    dirty = subprocess.run(
        [*git, "status", "--porcelain", "--", "."], capture_output=True, text=True
    ).stdout.strip()
    return {
        "processed": time.strftime("%Y-%m-%d %H:%M:%S"),
        "commit": commit + ("+dirty" if dirty else ""),
        "mic_gain": round(gain, 2),
        "asr": {"en": EN_MODEL, "no": NO_MODEL_REPO, "compute_type": compute_type()},
        "host": socket.gethostname(),
        "config": config.load(),
    }


def load_tracks(d: Path) -> dict[str, np.ndarray]:
    """Every stream placed on one clock, one track per role, all the same length.

    Calls have "me" and "others". A room recording from the phone has only "room".
    """
    parts: dict[str, list[tuple[float, np.ndarray]]] = {}
    for meta_path in sorted(d.glob("*-*-*.json")):
        m = json.loads(meta_path.read_text())
        pcm = meta_path.with_suffix(".pcm")
        if not pcm.exists():
            continue
        audio = np.fromfile(pcm, dtype="<i2").astype(np.float32) / 32768.0
        parts.setdefault(m["role"], []).append(
            (m["offset_s"], to_rate(audio, m.get("rate", RATE)))
        )
    length = max(
        [int(off * RATE) + len(a) for role in parts.values() for off, a in role] or [0]
    )
    tracks = {}
    for role, items in parts.items():
        t = np.zeros(length, dtype=np.float32)
        for off, a in items:
            s = int(off * RATE)
            t[s : s + len(a)] += a
        tracks[role] = np.clip(t, -1, 1)
    return tracks


def build_tracks(d: Path) -> tuple[np.ndarray, np.ndarray]:
    tracks = load_tracks(d)
    empty = np.zeros(max((len(t) for t in tracks.values()), default=0), np.float32)
    return tracks.get("me", empty), tracks.get("others", empty)


def is_room(d: Path) -> bool:
    """A recording from the phone app: one track with everyone in the room on it."""
    return any(
        json.loads(p.read_text()).get("role") == "room" for p in d.glob("*-*-*.json")
    )


# Meet events ----------------------------------------------------------------------
def parse_events(d: Path, t0: float) -> dict:
    """Roster, per-name speaking intervals and my muted intervals from the extension."""
    p = d / "events.jsonl"
    out = {"roster": [], "self": None, "speaking": {}, "muted": [], "title": None}
    if not p.exists():
        return out
    evs = [json.loads(line) for line in p.read_text().splitlines() if line.strip()]
    evs.sort(key=lambda e: e.get("t", 0))
    roster: list[str] = []
    for i, e in enumerate(evs):
        t = e["t"] / 1000 - t0
        nxt = evs[i + 1]["t"] / 1000 - t0 if i + 1 < len(evs) else t + 1
        dt = min(max(nxt - t, 0), 1.5)
        out["self"] = e.get("self") or out["self"]
        out["title"] = e.get("title") or out["title"]
        for name in e.get("participants", []):
            if name not in roster:
                roster.append(name)
        for name in e.get("speaking", []):
            out["speaking"].setdefault(name, []).append((t, t + dt))
        if e.get("muted"):
            out["muted"].append((t, t + dt))
    out["roster"] = roster
    return out


def overlap(a: list[tuple[float, float]], b: list[tuple[float, float]]) -> float:
    total = 0.0
    for s1, e1 in a:
        for s2, e2 in b:
            total += max(0.0, min(e1, e2) - max(s1, s2))
    return total


# My turns -------------------------------------------------------------------------
def mic_gain(me: np.ndarray) -> float:
    """Gain that brings my loudest speech to about -12 dBFS.

    Slack levels the mic on its side, so a quiet mic still sounds fine in the call, but
    the raw track can sit near -50 dBFS and the VAD then misses whole sentences.
    """
    frame = RATE // 20
    n = len(me) // frame
    if n == 0:
        return 1.0
    rms = np.sqrt((me[: n * frame].reshape(n, frame) ** 2).mean(1))
    peak = float(np.percentile(rms, 99.5))
    return float(np.clip(0.25 / peak, 1.0, 40.0)) if peak > 0 else 1.0


def my_turns(
    me: np.ndarray, others: np.ndarray, muted: list, gain: float = 1.0
) -> list[dict]:
    from faster_whisper.vad import VadOptions, get_speech_timestamps

    if not me.any():
        return []
    ts = get_speech_timestamps(
        np.clip(me * gain, -1, 1),
        VadOptions(
            min_silence_duration_ms=700, speech_pad_ms=200, min_speech_duration_ms=300
        ),
    )
    frame = RATE // 20  # 50 ms
    turns = []
    for seg in ts:
        s, e = seg["start"], seg["end"]
        n = (e - s) // frame
        if n == 0:
            continue
        m_rms = np.sqrt((me[s : s + n * frame].reshape(n, frame) ** 2).mean(1))
        o_rms = np.sqrt((others[s : s + n * frame].reshape(n, frame) ** 2).mean(1))
        # Speaker bleed: while the call is loud, the mic hears it at a fraction of its
        # level. Frames like that are not mine; pauses and my own speech are.
        bleed = (o_rms > 0.01) & (m_rms <= 0.5 * o_rms)
        # Smooth over 0.5 s so single frames do not split or join turns.
        bleed = np.convolve(bleed.astype(float), np.ones(10) / 10, mode="same") > 0.5
        for a, b in runs(~bleed):
            if b - a < 10 or m_rms[a:b].max() * gain < 0.02:
                continue
            start, end = (s + a * frame) / RATE, (s + b * frame) / RATE
            if any(overlap([(start, end)], [mu]) > 0.5 * (end - start) for mu in muted):
                continue
            turns.append({"start": start, "end": end, "track": "me"})
    return turns


def runs(mask: np.ndarray) -> list[tuple[int, int]]:
    """Start and end index of each run of True values."""
    padded = np.concatenate([[False], mask, [False]]).astype(int)
    edges = np.flatnonzero(np.diff(padded))
    return list(zip(edges[::2], edges[1::2]))


# Others -----------------------------------------------------------------------------
def free_gpu() -> None:
    """Give cached GPU memory back, so the Whisper models fit on an 8 GB card."""
    import gc

    import torch

    gc.collect()
    if torch.cuda.is_available():
        torch.cuda.empty_cache()


def compute_type() -> str:
    """float16 on a big GPU. int8 weights below 12 GB, so both Whisper models fit."""
    import torch

    total = torch.cuda.get_device_properties(0).total_memory
    return "float16" if total >= 12 * 2**30 else "int8_float16"


def diarize(others: np.ndarray, k: int) -> tuple[list[dict], dict]:
    import senko

    if not others.size or np.sqrt((others**2).mean()) < 1e-4:
        return [], {}
    d = senko.Diarizer(device="cuda", warmup=False, quiet=True)
    if k > 0:
        for c in (d.spectral_cluster, getattr(d.spectral_cluster, "cluster", None)):
            if c is not None and hasattr(c, "k"):
                c.k = k
        d.umap_hdbscan_cluster = d.spectral_cluster
    r = d.diarize_samples(others, sample_rate=RATE)
    del d
    free_gpu()
    if not r:
        return [], {}
    segs = [
        {
            "start": float(s["start"]),
            "end": float(s["end"]),
            "speaker": str(s["speaker"]),
        }
        for s in r["merged_segments"]
    ]
    return segs, {k: np.asarray(v) for k, v in r["speaker_centroids"].items()}


def name_clusters(
    segs: list[dict], centroids: dict, ev: dict, my_name: str
) -> dict[str, dict]:
    """Map senko cluster ids to {name, how}. Meet speaker events first, then voiceprints."""
    names: dict[str, dict] = {}
    me_aliases = {my_name, ev.get("self")}
    by_cluster: dict[str, list] = {}
    for s in segs:
        by_cluster.setdefault(s["speaker"], []).append((s["start"], s["end"]))
    # The extension's speaking hints are unverified on live calls; use them only when trusted.
    speaking = ev["speaking"] if config.load().get("trust_meet_speaking") else {}
    for cid, spans in by_cluster.items():
        scores = {
            n: overlap(spans, iv) for n, iv in speaking.items() if n not in me_aliases
        }
        total = sum(scores.values())
        if total:
            best = max(scores, key=lambda n: scores[n])
            if scores[best] >= 2.0 and scores[best] >= 0.5 * total:
                names[cid] = {
                    "name": best,
                    "how": f"meet ({scores[best]:.0f}s overlap)",
                }
    for cid in by_cluster:
        if cid in names or cid not in centroids:
            continue
        name, score, margin = voices.match(centroids[cid], exclude={my_name})
        if name:
            names[cid] = {
                "name": name,
                "how": f"voiceprint ({score:.2f}, margin {margin:.2f})",
            }
    n = 0
    for cid in sorted(by_cluster):
        if cid not in names:
            n += 1
            names[cid] = {"name": None, "how": "unknown", "label": f"S{n}"}
    return names


def name_room_clusters(segs: list[dict], centroids: dict) -> dict[str, dict]:
    """Map senko cluster ids to {name, how, label} for a room recording.

    Every cluster is matched against the voiceprints, the recorder's own included.
    One name goes to one cluster at most: the best-scoring cluster gets it, and the
    others try their next match. The rest are numbered by when they first speak.
    """
    first: dict[str, float] = {}
    for s in segs:
        first[s["speaker"]] = min(first.get(s["speaker"], s["start"]), s["start"])
    order = sorted(first, key=lambda c: first[c])
    names: dict[str, dict] = {}
    taken: set[str] = set()
    todo = [c for c in order if c in centroids]
    while todo:
        best = None
        for cid in todo:
            name, score, margin, domain = voices.match_room(centroids[cid], taken)
            if name and (best is None or score > best[2]):
                best = (cid, name, score, margin, domain)
        if best is None:
            break
        cid, name, score, margin, domain = best
        names[cid] = {
            "name": name,
            "how": f"voiceprint from {domain} audio ({score:.2f}, margin {margin:.2f})",
        }
        taken.add(name)
        todo.remove(cid)
    n = 0
    for cid in order:
        if cid not in names:
            n += 1
            names[cid] = {"name": None, "how": "unknown", "label": f"S{n}"}
    return names


# ASR --------------------------------------------------------------------------------
class Asr:
    def __init__(self) -> None:
        import torch  # noqa: F401  (loads the CUDA libraries CTranslate2 needs)
        from faster_whisper import WhisperModel
        from huggingface_hub import snapshot_download

        ct = compute_type()
        self.en = WhisperModel(EN_MODEL, device="cuda", compute_type=ct)
        nb = Path(
            snapshot_download(
                NO_MODEL_REPO,
                allow_patterns=["ct2/*", "preprocessor_config.json", "tokenizer.json"],
            )
        )
        # The repo's ct2/ folder lacks the preprocessor config (128 mel bins) and the
        # tokenizer, so assemble a complete model folder from links.
        model_dir = Path.home() / ".local/share/meetrec/models/nb-whisper-large"
        model_dir.mkdir(parents=True, exist_ok=True)
        for src in [
            *(nb / "ct2").iterdir(),
            nb / "preprocessor_config.json",
            nb / "tokenizer.json",
        ]:
            link = model_dir / src.name
            if link.is_symlink() or link.exists():
                link.unlink()
            link.symlink_to(src.resolve())
        self.no = WhisperModel(str(model_dir), device="cuda", compute_type=ct)

    def language(self, audio: np.ndarray) -> tuple[str, float, float]:
        """("en" or "no", confidence between the two, share of all languages they hold)."""
        _, _, probs = self.en.detect_language(audio)
        p = dict(probs)
        no = sum(p.get(code, 0.0) for code in NORWEGIANISH)
        en = p.get("en", 0.0)
        both = no + en + 1e-9
        lang = "no" if no >= en else "en"
        return lang, max(no, en) / both, both

    def transcribe(self, audio: np.ndarray, lang: str, prompt: str) -> str:
        model = self.no if lang == "no" else self.en
        segs, _ = model.transcribe(
            audio,
            language=lang,
            beam_size=5,
            vad_filter=False,
            condition_on_previous_text=False,
            initial_prompt=prompt or None,
        )
        out = []
        for s in segs:
            text = s.text.strip()
            if not text or HALLUCINATIONS.match(text):
                continue
            if s.no_speech_prob > 0.6 and s.avg_logprob < -1.0:
                continue
            out.append(text)
        return " ".join(out)


def merge_turns(
    turns: list[dict], gap: float = 1.0, max_len: float = 60.0
) -> list[dict]:
    turns = sorted(turns, key=lambda t: (t["speaker"], t["start"]))
    merged: list[dict] = []
    for t in turns:
        p = merged[-1] if merged else None
        if (
            p
            and p["speaker"] == t["speaker"]
            and t["start"] - p["end"] <= gap
            and t["end"] - p["start"] <= max_len
        ):
            p["end"] = max(p["end"], t["end"])
        else:
            merged.append(dict(t))
    return sorted(merged, key=lambda t: t["start"])


def speech_pieces(audio: np.ndarray) -> list[list]:
    """Split a turn at pauses of 300 ms or more: [start_sample, end_sample, lang]."""
    from faster_whisper.vad import VadOptions, get_speech_timestamps

    ts = get_speech_timestamps(
        audio, VadOptions(min_silence_duration_ms=300, speech_pad_ms=100)
    )
    return [[s["start"], s["end"], None] for s in ts]


# A piece goes to the meeting's other language only on clear evidence. Whisper's
# language guess on short Norwegian pieces often says English (2026-11-16: 8 of 207
# turns in an all-Norwegian Meet).
SWITCH_CONF = 0.9
SWITCH_MIN_S = 2.0


def transcribe_turns(
    turns, me, others, asr: Asr, prompt: str, force: str | None = None
) -> None:
    """Pick English or Norwegian per piece of speech, so a speaker can switch mid-turn.

    With `force` ("no" or "en") every piece uses that language.
    """

    def clip(t):
        src = me if t["track"] == "me" else others
        return src[int(t["start"] * RATE) : int(t["end"] * RATE)]

    votes: dict[str, dict[str, float]] = {}
    for t in turns:
        audio = clip(t)
        t["pieces"] = []
        for a, b, _ in speech_pieces(audio):
            secs = (b - a) / RATE
            if force:
                t["pieces"].append([a, b, force])
                continue
            lang, conf, share = asr.language(audio[a:b])
            # Short noise reads as some other language ("Продолжение следует..."): drop it.
            if share < 0.5 and secs < 2.0:
                continue
            piece = [a, b, lang if secs >= 1.0 else None, conf, secs]
            t["pieces"].append(piece)
            if piece[2]:
                v = votes.setdefault(t["speaker"], {})
                v[lang] = v.get(lang, 0) + secs * conf
    overall: dict[str, float] = {}
    for v in votes.values():
        for lang, w in v.items():
            overall[lang] = overall.get(lang, 0) + w
    default = force or (max(overall, key=lambda k: overall[k]) if overall else "no")

    for t in turns:
        audio = clip(t)
        pieces = t.pop("pieces")
        v = votes.get(t["speaker"])
        fallback = max(v, key=lambda k: v[k]) if v else default
        for p in pieces:
            # Leave the meeting's main language only for a long, clear piece.
            if (
                len(p) > 3
                and p[2]
                and p[2] != default
                and (p[3] < SWITCH_CONF or p[4] < SWITCH_MIN_S)
            ):
                p[2] = None
        pieces = [p[:3] for p in pieces]
        # Pieces under 1 s take the language of the piece before them, or after them.
        for i, p in enumerate(pieces):
            if p[2] is None:
                near = [q[2] for q in pieces[i - 1 :: -1] if q[2]] if i else []
                near += [q[2] for q in pieces[i + 1 :] if q[2]]
                p[2] = near[0] if near else fallback
        # Transcribe each run of same-language pieces as one unit.
        runs_: list[list] = []
        for a, b, lang in pieces:
            if runs_ and runs_[-1][2] == lang:
                runs_[-1][1] = b
            else:
                runs_.append([a, b, lang])
        texts, secs_by_lang = [], {}
        for a, b, lang in runs_:
            text = asr.transcribe(audio[a:b], lang, prompt)
            if text:
                texts.append(text)
                secs_by_lang[lang] = secs_by_lang.get(lang, 0) + (b - a)
        t["text"] = " ".join(texts)
        t["lang"] = (
            max(secs_by_lang, key=lambda k: secs_by_lang[k])
            if secs_by_lang
            else fallback
        )
        t["langs"] = sorted(secs_by_lang)


# Output -----------------------------------------------------------------------------
def fmt_ts(sec: float) -> str:
    sec = int(sec)
    return (
        f"{sec // 3600}:{sec % 3600 // 60:02d}:{sec % 60:02d}"
        if sec >= 3600
        else f"{sec // 60:02d}:{sec % 60:02d}"
    )


def speaker_number(label: str) -> str:
    """ "S2" -> "Speaker 2", the name an unknown room speaker gets in the transcript."""
    return f"Speaker {label[1:]}" if re.fullmatch(r"S\d+", label) else label


def display_name(t: dict, clusters: dict) -> str:
    if t["track"] == "me":
        return config.load()["my_name"]
    c = clusters[t["speaker"]]
    if c["name"]:
        return c["name"]
    if t["track"] == "room":
        return speaker_number(c["label"])
    return f"Unknown speaker {c['label']}"


def write_transcript(d: Path) -> None:
    info = json.loads((d / "session.json").read_text())
    clusters = info["clusters"]
    turns = info["turns"]
    lines = [f"# {info['heading']}", ""]
    lines.append(f"- Date: {info['date']}")
    lines.append(f"- Length: {fmt_ts(info['duration'])}")
    room = info.get("mode") == "room"
    named = sorted({c["name"] for c in clusters.values() if c["name"]})
    present = named if room else [config.load()["my_name"]] + named
    unknown = sorted(
        (c["label"] for c in clusters.values() if not c["name"]),
        key=lambda s: (len(s), s),
    )
    if room:
        present += [speaker_number(u) for u in unknown]
    lines.append(f"- Speakers: {', '.join(present) or 'nobody heard'}")
    if unknown:
        shown = ", ".join(speaker_number(u) if room else u for u in unknown)
        lines.append(
            f'- Not yet named: {shown}. Run `meetrec label "{d}" {unknown[0]}="Full Name"`.'
        )
    if info.get("roster"):
        lines.append(f"- Meet participants: {', '.join(info['roster'])}")
    how = "; ".join(
        f"{c['name'] or c.get('label')}: {c['how']}" for c in clusters.values()
    )
    if room:
        lines.append(f"- Name source: {how or 'no speech found'}")
    else:
        lines.append(f"- Name source: {how or 'only my microphone track'}")
    if room:
        lines.append(
            "- Method: one phone on the table recorded the room; senko diarization on that "
            "track, names from stored voiceprints; Norwegian turns by NbAiLab "
            "nb-whisper-large, English turns by Whisper large-v3-turbo."
        )
    else:
        lines.append(
            "- Method: my mic and the call audio recorded as separate tracks; senko "
            "diarization on the call track; Norwegian turns by NbAiLab nb-whisper-large, "
            "English turns by Whisper large-v3-turbo."
        )
    lines.append("")
    prev = None
    for t in turns:
        if not t.get("text"):
            continue
        name = display_name(t, clusters)
        if name == prev:
            lines[-2] += " " + t["text"]
            continue
        # Mark turns in the meeting's second language, e.g. [en] in a Norwegian meeting.
        langs = t.get("langs") or [t["lang"]]
        tag = f" [{'+'.join(langs)}]" if langs != [info["main_lang"]] else ""
        lines += [f"**[{fmt_ts(t['start'])}] {name}:**{tag} {t['text']}", ""]
        prev = name
    (d / "transcript.md").write_text("\n".join(lines).rstrip() + "\n")


def summarize(d: Path) -> None:
    cfg = config.load()
    if not cfg.get("summary") or not shutil.which("claude"):
        return
    prompt = (
        "Summarize this meeting transcript for the person who recorded it "
        f"({cfg['my_name']}). Write in the language most of the meeting was held in. "
        "Start with the outcome in two or three sentences. Then list decisions, then action "
        "items as a table with owner and item. Use the speaker names exactly as given. "
        "Plain language, no em dashes, no headings above level 2. Output Markdown only.\n\n"
    )
    transcript = (d / "transcript.md").read_text()
    try:
        r = subprocess.run(
            ["claude", "-p", "--model", cfg["summary_model"]],
            input=prompt + transcript,
            capture_output=True,
            text=True,
            timeout=600,
        )
        if r.returncode == 0 and r.stdout.strip():
            (d / "summary.md").write_text(r.stdout.strip() + "\n")
        else:
            log.warning("summary failed: %s", r.stderr[-500:])
    except subprocess.TimeoutExpired:
        log.warning("summary timed out")


def safe_name(s: str) -> str:
    return re.sub(r"[^\w .,&()+-]+", "", s).strip()[:80] or "call"


def new_out_dir(label: str, t0: float) -> Path:
    stamp = time.strftime("%Y-%m-%d %H%M", time.localtime(t0))
    out = config.root() / safe_name(f"{stamp} {label}")
    i = 2
    while out.exists():
        out = config.root() / safe_name(f"{stamp} {label} {i}")
        i += 1
    out.mkdir()
    return out


def process_room(d: Path) -> Path:
    """A meeting recorded by the phone app: one track, several people in one room."""
    cfg = config.load()
    meta = json.loads((d / "meta.json").read_text())
    t0 = meta["start"]
    room = load_tracks(d).get("room")
    if room is None or not room.any():
        raise ValueError(f"{d.name}: the room track is empty")
    # A phone on the table records far-field speech with no AGC, often quiet.
    gain = mic_gain(room)
    room = np.clip(room * gain, -1, 1)
    log.info("%s: room recording, %.0f s, gain %.1fx", d.name, len(room) / RATE, gain)

    hint = int(meta.get("speakers") or 0)
    segs, centroids = diarize(room, hint if 2 <= hint <= 15 else 0)
    clusters = name_room_clusters(segs, centroids)
    turns = merge_turns(
        [
            {
                "start": s["start"],
                "end": s["end"],
                "track": "room",
                "speaker": s["speaker"],
            }
            for s in segs
        ]
    )
    names = [c["name"] for c in clusters.values() if c["name"]]
    prompt = ", ".join(dict.fromkeys(names + cfg["vocabulary"])) + "."
    asr = Asr()
    force = meta.get("language") or cfg.get("language")
    transcribe_turns(turns, room, room, asr, prompt, force)
    del asr

    langs: dict[str, float] = {}
    for t in turns:
        langs[t["lang"]] = langs.get(t["lang"], 0) + t["end"] - t["start"]
    label = apps.folder_label("room", meta.get("title"))
    out = new_out_dir(label, t0)
    sf.write(out / "room.flac", room, RATE)
    for cid, c in clusters.items():
        if cid in centroids:
            c["centroid"] = [round(float(x), 5) for x in centroids[cid]]
    session = {
        "heading": f"{label}, {time.strftime('%Y-%m-%d %H:%M', time.localtime(t0))}",
        "date": time.strftime("%Y-%m-%d %H:%M", time.localtime(t0)),
        "app": "room",
        "mode": "room",
        "start": t0,
        "duration": len(room) / RATE,
        "roster": [],
        "phone": meta.get("phone", {}),
        "main_lang": max(langs, key=lambda k: langs[k]) if langs else "no",
        "clusters": clusters,
        "turns": turns,
        "pipeline": pipeline_info(gain),
    }
    (out / "session.json").write_text(json.dumps(session, indent=1, ensure_ascii=False))
    write_transcript(out)
    if any(t.get("text") for t in turns):
        summarize(out)
    archive_raw(d, out)
    shutil.rmtree(d)
    log.info("done: %s", out)
    return out


def process(d: Path) -> Path:
    if is_room(d):
        return process_room(d)
    cfg = config.load()
    meta = json.loads((d / "meta.json").read_text())
    t0 = meta["start"]
    me, others = build_tracks(d)
    ev = parse_events(d, t0)
    log.info("%s: %.0f s of audio, roster %s", d.name, len(me) / RATE, ev["roster"])

    gain = mic_gain(me)
    log.info("mic gain %.1fx", gain)
    mine = my_turns(me, others, ev["muted"], gain)
    roster_others = [n for n in ev["roster"] if n not in (ev["self"], cfg["my_name"])]
    # A roster scraped from the Meet page can be wrong; only trust a plausible size.
    k = len(roster_others) if 1 <= len(roster_others) <= 15 else 0
    segs, centroids = diarize(others, k)
    clusters = name_clusters(segs, centroids, ev, cfg["my_name"])

    turns = [dict(t, speaker="me") for t in mine]
    turns += [
        {
            "start": s["start"],
            "end": s["end"],
            "track": "others",
            "speaker": s["speaker"],
        }
        for s in segs
    ]
    turns = merge_turns(turns)

    names = (
        [cfg["my_name"]]
        + [c["name"] for c in clusters.values() if c["name"]]
        + roster_others
    )
    prompt = ", ".join(dict.fromkeys(names + cfg["vocabulary"])) + "."
    asr = Asr()
    force = meta.get("language") or cfg.get("language")
    transcribe_turns(turns, np.clip(me * gain, -1, 1), others, asr, prompt, force)
    del asr

    langs: dict[str, float] = {}
    for t in turns:
        langs[t["lang"]] = langs.get(t["lang"], 0) + t["end"] - t["start"]
    label = apps.folder_label(meta["app"], meta.get("title") or ev["title"])
    stamp = time.strftime("%Y-%m-%d %H%M", time.localtime(t0))
    out = config.root() / safe_name(f"{stamp} {label}")
    i = 2
    while out.exists():
        out = config.root() / safe_name(f"{stamp} {label} {i}")
        i += 1
    out.mkdir()

    sf.write(out / "me.flac", me, RATE)
    sf.write(out / "others.flac", others, RATE)
    if (d / "events.jsonl").exists():
        shutil.copy(d / "events.jsonl", out / "events.jsonl")
    for cid, c in clusters.items():
        if cid in centroids:
            c["centroid"] = [round(float(x), 5) for x in centroids[cid]]
    session = {
        "heading": f"{label}, {time.strftime('%Y-%m-%d %H:%M', time.localtime(t0))}",
        "date": time.strftime("%Y-%m-%d %H:%M", time.localtime(t0)),
        "app": meta["app"],
        "start": t0,
        "duration": len(me) / RATE,
        "roster": ev["roster"],
        "main_lang": max(langs, key=lambda k: langs[k]) if langs else "no",
        "clusters": clusters,
        "turns": turns,
        "pipeline": pipeline_info(gain),
    }
    (out / "session.json").write_text(json.dumps(session, indent=1, ensure_ascii=False))
    write_transcript(out)

    # Names bound by Meet's own speaker highlight are reliable enough to learn voices from.
    for cid, c in clusters.items():
        if c["how"].startswith("meet") and "centroid" in c:
            voices.enroll(c["name"], c["centroid"], out.name)

    summarize(out)
    archive_raw(d, out)
    shutil.rmtree(d)
    log.info("done: %s", out)
    return out


def redo(out: Path, language: str | None = None) -> Path:
    """Transcribe a finished call again from its saved audio, e.g. after a pipeline fix.

    Uses the raw streams in raw/ when the folder has them, else the two mixed tracks.
    The new folder takes the old name. The old results move to .history/, so runs of
    different pipeline versions can be compared.
    """
    session = json.loads((out / "session.json").read_text())
    start = session.get("start") or time.mktime(
        time.strptime(session["date"], "%Y-%m-%d %H:%M")
    )
    root = config.root()
    q = root / ".redo" / out.name
    if q.exists():
        # Left by a redo that failed. It only holds copies of out/'s audio.
        shutil.rmtree(q)
    q.mkdir(parents=True)
    raw = out / "raw"
    if raw.is_dir() and any(raw.glob("*.flac")):
        for f in raw.iterdir():
            if f.suffix == ".flac":
                if f.stat().st_size == 0:  # a stream that never got audio
                    continue
                audio, _ = sf.read(f, dtype="int16")
                (q / f"{f.stem}.pcm").write_bytes(audio.astype("<i2").tobytes())
            elif f.is_file():
                shutil.copy2(f, q / f.name)
    else:
        roles = ("room",) if session.get("mode") == "room" else ("me", "others")
        for role in roles:
            audio, _ = sf.read(out / f"{role}.flac", dtype="int16")
            stem = f"{role}-0-000000000"
            (q / f"{stem}.pcm").write_bytes(audio.astype("<i2").tobytes())
            (q / f"{stem}.json").write_text(
                json.dumps({"role": role, "node": 0, "offset_s": 0.0, "rate": RATE})
            )
        if (out / "events.jsonl").exists():
            shutil.copy(out / "events.jsonl", q / "events.jsonl")
    if not (q / "meta.json").exists():
        (q / "meta.json").write_text(
            json.dumps({"app": session["app"], "start": start})
        )
    if language:
        meta = json.loads((q / "meta.json").read_text())
        (q / "meta.json").write_text(json.dumps(meta | {"language": language}))
    new = process(q)
    # Files added by hand (labels log, Slack's own transcript) carry over.
    for f in out.iterdir():
        if f.is_file() and not (new / f.name).exists():
            shutil.copy2(f, new / f.name)
    # The new folder holds the same raw streams, so the old copy is not needed twice.
    if raw.is_dir() and len(list((new / "raw").glob("*.flac"))) == len(
        list(raw.glob("*.flac"))
    ):
        shutil.rmtree(raw)
    history = root / ".history"
    history.mkdir(exist_ok=True)
    stamp = time.strftime("%Y-%m-%d %H%M%S")
    out.rename(history / f"{out.name} (replaced {stamp})")
    new.rename(out)
    return out


def merge(outs: list[Path]) -> Path:
    """Join finished recordings of one call (e.g. after leaving and rejoining) into one.

    The raw streams of every folder go into one recording, placed on the first
    folder's clock, and that is transcribed again. The old folders move to .history/.
    """
    if len(outs) < 2:
        raise SystemExit("merge needs at least two recording folders")
    starts = []
    for out in outs:
        session = json.loads((out / "session.json").read_text())
        if not any((out / "raw").glob("*.flac")):
            raise SystemExit(f"{out} has no raw streams, so it cannot be merged")
        start = session.get("start") or time.mktime(
            time.strptime(session["date"], "%Y-%m-%d %H:%M")
        )
        starts.append((start, session["app"], out))
    starts.sort()
    t0, app = starts[0][0], starts[0][1]
    root = config.root()
    q = root / ".redo" / starts[0][2].name
    if q.exists():
        shutil.rmtree(q)
    q.mkdir(parents=True)
    end = t0
    for start, _, out in starts:
        shift = start - t0
        raw = out / "raw"
        for meta_path in raw.glob("*-*-*.json"):
            flac = meta_path.with_suffix(".flac")
            # A stream that closed before any audio arrived is saved as an empty file.
            if not flac.exists() or flac.stat().st_size == 0:
                continue
            m = json.loads(meta_path.read_text())
            m["offset_s"] += shift
            stem = f"{m['role']}-{m['node']}-{int(m['offset_s'] * 1000):09d}"
            audio, rate = sf.read(flac, dtype="int16")
            (q / f"{stem}.pcm").write_bytes(audio.astype("<i2").tobytes())
            (q / f"{stem}.json").write_text(json.dumps(m, indent=1))
            end = max(end, start + m["offset_s"] - shift + len(audio) / rate)
        # Event logs carry wall-clock times, so they join by plain concatenation.
        for name in ("events.jsonl", "live.jsonl"):
            if (raw / name).exists():
                with open(q / name, "a") as f:
                    f.write((raw / name).read_text())
    (q / "meta.json").write_text(
        json.dumps(
            {
                "app": app,
                "start": t0,
                "end": end,
                "merged_from": [o.name for _, _, o in starts],
            },
            indent=2,
        )
    )
    # Move the parts aside first, so the merged call takes the first part's name.
    history = root / ".history"
    history.mkdir(exist_ok=True)
    stamp = time.strftime("%Y-%m-%d %H%M%S")
    moved = []
    for _, _, out in starts:
        dest = history / f"{out.name} (merged {stamp})"
        out.rename(dest)
        moved.append((dest, out))
    try:
        new = process(q)
    except BaseException:
        for dest, out in moved:
            dest.rename(out)
        raise
    return new


def relabel(
    out: Path, assignments: dict[str, str], unsure: frozenset[str] = frozenset()
) -> None:
    """Name unknown or wrong clusters by hand and teach the voiceprint library.

    Speakers listed in `unsure` get the name but do not train their voiceprint.
    """
    p = out / "session.json"
    session = json.loads(p.read_text())
    by_label = {
        c.get("label") or c["name"]: cid for cid, c in session["clusters"].items()
    }
    # Room transcripts show unknown speakers as "Speaker 2"; accept that form too.
    by_label |= {speaker_number(k): v for k, v in by_label.items()}
    domain = "room" if session.get("mode") == "room" else "call"
    for key, name in assignments.items():
        cid = by_label.get(key) or (key if key in session["clusters"] else None)
        if not cid:
            raise SystemExit(
                f"no speaker {key!r} in {out}; known: {', '.join(by_label)}"
            )
        c = session["clusters"][cid]
        with open(out / "labels.jsonl", "a") as f:
            entry = {"t": time.time(), "cluster": cid, "was": c["name"], "name": name}
            f.write(json.dumps(entry | {"unsure": key in unsure}, ensure_ascii=False))
            f.write("\n")
        c["name"] = name
        if key in unsure:
            c["how"] = "labelled by hand, unsure, voice not saved"
            continue
        c["how"] = "labelled by hand"
        if "centroid" in c:
            voices.enroll(name, c["centroid"], out.name, domain)
    p.write_text(json.dumps(session, indent=1, ensure_ascii=False))
    write_transcript(out)
    if (out / "summary.md").exists():
        summarize(out)


def enroll_me(count: int = 10) -> int:
    """Learn the recorder's own voice from the mic track of recent calls.

    Call recordings never enroll the recorder (their mic track is named by its track,
    not by voice), but a room recording needs that print to name them. Uses only the
    stretches of the mic track where the call audio is quiet, so no one else is on it.
    Returns how many calls gave a print.
    """
    cfg = config.load()
    root = config.root()
    calls = sorted(
        (
            d
            for d in root.iterdir()
            if (d / "me.flac").exists() and (d / "others.flac").exists()
        ),
        key=lambda d: d.name,
        reverse=True,
    )
    done = 0
    for d in calls:
        if done >= count:
            break
        me, _ = sf.read(d / "me.flac", dtype="float32")
        others, _ = sf.read(d / "others.flac", dtype="float32")
        n = min(len(me), len(others))
        me, others = me[:n], others[:n]
        gain = mic_gain(me)
        turns = [
            t for t in my_turns(me, others, [], gain) if t["end"] - t["start"] >= 1.5
        ]
        pieces, total = [], 0.0
        for t in turns:
            pieces.append(me[int(t["start"] * RATE) : int(t["end"] * RATE)])
            total += t["end"] - t["start"]
            if total >= 120:
                break
        if total < 20:
            log.info("%s: only %.0f s of clean speech, skipped", d.name, total)
            continue
        audio = np.clip(np.concatenate(pieces) * gain, -1, 1)
        segs, centroids = diarize(audio, 0)
        if not centroids:
            continue
        talk: dict[str, float] = {}
        for sg in segs:
            talk[sg["speaker"]] = talk.get(sg["speaker"], 0) + sg["end"] - sg["start"]
        main = max(talk, key=lambda c: talk[c]) if talk else next(iter(centroids))
        if talk and talk[main] < 0.8 * sum(talk.values()):
            log.info("%s: mic track holds more than one voice, skipped", d.name)
            continue
        voices.enroll(cfg["my_name"], centroids[main], d.name, "call")
        log.info("%s: enrolled %.0f s", d.name, total)
        done += 1
    return done


def notify_done(out: Path) -> None:
    # The processing service exits right away, so the notification waits in its own unit.
    script = (
        "a=$(notify-send --app-name=meetrec --icon=document-new --expire-time=60000 "
        '--action=open="Open transcript" "Transcript ready" "$(basename "$1")"); '
        '[ "$a" = open ] && xdg-open "$1/transcript.md"'
    )
    subprocess.run(
        [
            "systemd-run",
            "--user",
            "--collect",
            "--quiet",
            "sh",
            "-c",
            script,
            "sh",
            str(out),
        ],
        check=False,
    )


# When another program holds the GPU, wait and try again instead of failing the
# recording: every 10 minutes, for up to a day.
GPU_RETRY_S = 600
GPU_RETRY_MAX = 144


def gpu_out_of_memory(e: BaseException) -> bool:
    text = f"{type(e).__name__} {e}".lower()
    return "out of memory" in text and ("cuda" in text or "cublas" in text)


def retry_later(d: Path) -> bool:
    """Count one GPU retry for d and start the queue again later. False when used up."""
    tries_file = d / "gpu_retries"
    tries = int(tries_file.read_text()) + 1 if tries_file.exists() else 1
    if tries > GPU_RETRY_MAX:
        return False
    tries_file.write_text(str(tries))
    subprocess.run(
        [
            "systemd-run",
            "--user",
            "--collect",
            "--quiet",
            f"--on-active={GPU_RETRY_S}",
            "systemctl",
            "--user",
            "start",
            "--no-block",
            "meetrec-process.service",
        ],
        check=False,
    )
    return True


def process_queue() -> None:
    root = config.root()
    queue = root / ".queue"
    failed = root / ".failed"
    while True:
        items = sorted(queue.iterdir()) if queue.exists() else []
        if not items:
            return
        d = items[0]
        try:
            out = process(d)
            notify_done(out)
        except Exception as e:
            if gpu_out_of_memory(e) and retry_later(d):
                log.warning(
                    "%s: the GPU is full (another program is using it); trying again in %d min",
                    d.name,
                    GPU_RETRY_S // 60,
                )
                return
            log.exception("processing %s failed", d)
            failed.mkdir(exist_ok=True)
            d.rename(failed / d.name)
