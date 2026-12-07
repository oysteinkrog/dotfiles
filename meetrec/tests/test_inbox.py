"""The phone receiver: receipts, retries, conflicts and joining chunks into a recording.

Runs the real HTTP server on 127.0.0.1 against a temp meetings folder.
"""

from __future__ import annotations

import hashlib
import io
import json
import threading
import urllib.error
import urllib.request
import wave
from http.server import ThreadingHTTPServer

import numpy as np
import pytest

from meetrec import inbox

RATE = 16000


def wav(samples: np.ndarray, rate: int = RATE) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(samples.astype("<i2").tobytes())
    return buf.getvalue()


@pytest.fixture
def server(tmp_path, monkeypatch):
    monkeypatch.setenv("MEETREC_ROOT", str(tmp_path))
    monkeypatch.setattr(inbox, "start_processing", lambda: None)
    token = inbox.new_token("test-phone")
    store = inbox.Store()
    srv = ThreadingHTTPServer(("127.0.0.1", 0), inbox.make_handler(store))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"

    def call(method, path, body=None, headers=None, auth=True):
        h = dict(headers or {})
        if auth:
            h["Authorization"] = f"Bearer {token}"
        req = urllib.request.Request(base + path, data=body, method=method, headers=h)
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, json.load(r)
        except urllib.error.HTTPError as e:
            return e.code, json.load(e)

    yield call, tmp_path
    srv.shutdown()


def put(call, rid, n, data):
    sha = hashlib.sha256(data).hexdigest()
    return call("PUT", f"/v1/recordings/{rid}/chunks/{n}", data, {"X-Sha256": sha})


RID = "rec0001abcdef"


def test_needs_token(server):
    call, _ = server
    assert call("GET", "/v1/ping", auth=False)[0] == 401
    assert call("GET", "/v1/ping")[0] == 200


def test_chunk_receipt_and_retry(server):
    call, root = server
    data = wav(np.arange(RATE, dtype=np.int16))
    code, r = put(call, RID, 0, data)
    assert code == 200 and r["samples"] == RATE and r["rate"] == RATE
    assert (root / ".inbox" / RID / "chunk-00000.wav").read_bytes() == data
    # The same chunk again (the answer was lost) gets the same receipt.
    code2, r2 = put(call, RID, 0, data)
    assert code2 == 200 and r2 == r
    # Other bytes at the same index are a conflict.
    assert put(call, RID, 0, wav(np.zeros(10, dtype=np.int16)))[0] == 409


def test_rejects_bad_hash_and_non_wav(server):
    call, _ = server
    data = wav(np.zeros(100, dtype=np.int16))
    code, _ = call(
        "PUT", f"/v1/recordings/{RID}/chunks/1", data, {"X-Sha256": "0" * 64}
    )
    assert code == 422
    assert put(call, RID, 1, b"not a wav file")[0] == 422
    assert call("GET", "/v1/recordings/../../etc")[0] == 404


def manifest(chunks, **extra):
    return json.dumps(
        {"started_at_ms": 1_700_000_000_000, "chunks": chunks, **extra}
    ).encode()


def test_complete_reports_missing_then_queues(server):
    call, root = server
    a = wav(np.full(RATE, 100, dtype=np.int16))
    b = wav(np.full(RATE // 2, 200, dtype=np.int16))
    c = wav(np.full(RATE, 300, dtype=np.int16))
    sha = lambda d: hashlib.sha256(d).hexdigest()  # noqa: E731
    t0 = 1_700_000_000_000
    chunks = [
        {"index": 0, "sha256": sha(a), "segment": 0, "segment_start_ms": t0},
        {"index": 1, "sha256": sha(b), "segment": 0, "segment_start_ms": t0},
        # The app was killed and came back 10 s after the start.
        {"index": 2, "sha256": sha(c), "segment": 1, "segment_start_ms": t0 + 10_000},
    ]
    put(call, RID, 0, a)
    put(call, RID, 2, c)
    code, r = call("POST", f"/v1/recordings/{RID}/complete", manifest(chunks))
    assert code == 200 and not r["complete"] and r["missing"] == [1]

    put(call, RID, 1, b)
    body = manifest(chunks, title="Budget review", speakers=4)
    code, r = call("POST", f"/v1/recordings/{RID}/complete", body)
    assert code == 200 and r["complete"]
    q = root / ".queue" / r["queued_as"]
    meta = json.loads((q / "meta.json").read_text())
    assert meta["app"] == "room" and meta["title"] == "Budget review"
    assert meta["speakers"] == 4
    seg0 = np.fromfile(q / "room-0-000000000.pcm", dtype="<i2")
    assert len(seg0) == RATE + RATE // 2 and seg0[0] == 100 and seg0[-1] == 200
    m1 = json.loads((q / "room-1-000010000.json").read_text())
    assert m1["role"] == "room" and m1["offset_s"] == 10.0 and m1["rate"] == RATE
    # Chunk copies are gone once the recording is queued; receipts stay.
    assert not list((root / ".inbox" / RID).glob("*.wav"))

    # Repeating the call, or a late retry of a chunk, changes nothing.
    code, r2 = call("POST", f"/v1/recordings/{RID}/complete", body)
    assert r2["queued_as"] == r["queued_as"]
    assert put(call, RID, 1, b)[0] == 200
    assert len(list((root / ".queue").iterdir())) == 1
    code, st = call("GET", f"/v1/recordings/{RID}")
    assert st["complete"] and set(st["chunks"]) == {"0", "1", "2"}


def test_manifest_must_cover_every_stored_chunk(server):
    call, root = server
    a = wav(np.full(100, 1, dtype=np.int16))
    b = wav(np.full(100, 2, dtype=np.int16))
    put(call, RID, 0, a)
    put(call, RID, 1, b)
    only_a = manifest([{"index": 0, "sha256": hashlib.sha256(a).hexdigest()}])
    code, r = call("POST", f"/v1/recordings/{RID}/complete", only_a)
    assert code == 409 and not (root / ".inbox" / RID / "done.json").exists()
    # Listing a chunk twice is refused before anything is written.
    twice = manifest([{"index": 0, "sha256": hashlib.sha256(a).hexdigest()}] * 2)
    assert call("POST", f"/v1/recordings/{RID}/complete", twice)[0] == 422
    # A chunk the phone gave up on may be left out when it says so.
    skip = json.loads(only_a) | {"excluded": [1]}
    code, r = call("POST", f"/v1/recordings/{RID}/complete", json.dumps(skip).encode())
    assert code == 200 and r["complete"] and r["manifest_sha256"]
    # The same recording completed with another manifest is a conflict.
    both = manifest(
        [
            {"index": 0, "sha256": hashlib.sha256(a).hexdigest()},
            {"index": 1, "sha256": hashlib.sha256(b).hexdigest()},
        ]
    )
    assert call("POST", f"/v1/recordings/{RID}/complete", both)[0] == 409


def test_recording_belongs_to_its_phone(server):
    call, root = server
    put(call, RID, 0, wav(np.zeros(10, dtype=np.int16)))
    other = inbox.new_token("other-phone")
    data = wav(np.ones(10, dtype=np.int16))
    code, _ = call(
        "PUT",
        f"/v1/recordings/{RID}/chunks/1",
        data,
        {
            "X-Sha256": hashlib.sha256(data).hexdigest(),
            "Authorization": f"Bearer {other}",
        },
        auth=False,
    )
    assert code == 409
