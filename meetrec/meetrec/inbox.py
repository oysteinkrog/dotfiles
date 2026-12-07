"""Receiver for room recordings from the phone app, over plain HTTP on the tailnet.

The phone records 30 s WAV chunks and pushes each one here as soon as it is closed.
Every chunk is written to a temp file, checked against the phone's sha256, synced to
disk and renamed before the phone gets a receipt. The phone deletes nothing until it
holds a receipt for every chunk and the desktop has confirmed the whole manifest.

When the manifest arrives and every chunk is on disk, the chunks are joined into one
normal meetrec recording folder in ~/meetings/.queue (app "room", track role "room")
and the usual processing service transcribes it.

Routes (all need "Authorization: Bearer <token>"):
    GET  /v1/ping                          -> {"ok": true, ...}
    PUT  /v1/recordings/<id>/chunks/<n>    body: the WAV chunk, header X-Sha256
    POST /v1/recordings/<id>/complete      body: the manifest (JSON)
    GET  /v1/recordings/<id>               -> what the desktop has

Layout of ~/meetings/.inbox/<id>/:
    chunk-00012.wav, chunk-00012.json   the chunk and its receipt
    manifest.json                       written when the phone says it is done
    done.json                           the queue folder it became
"""

from __future__ import annotations

import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import shutil
import subprocess
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from . import config

log = logging.getLogger("meetrec.inbox")

PORT = 47834
API_VERSION = 1
ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")
SHA_RE = re.compile(r"^[0-9a-f]{64}$")
MAX_CHUNK = 16 * 2**20  # 30 s at 48 kHz stereo is 5.8 MB; 16 kHz mono is 0.96 MB
MAX_MANIFEST = 4 * 2**20
MAX_CHUNKS = 20_000  # about 7 days at 30 s each
MIN_FREE = 2 * 2**30


def inbox_root() -> Path:
    return config.root() / ".inbox"


# Tokens --------------------------------------------------------------------------
def _tokens_path() -> Path:
    return config.root() / "phone-tokens.json"


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def load_tokens() -> dict[str, dict]:
    p = _tokens_path()
    return json.loads(p.read_text()) if p.exists() else {}


def new_token(name: str) -> str:
    """Make a token for one phone. Only its hash is stored."""
    token = secrets.token_urlsafe(32)
    tokens = load_tokens()
    tokens[name] = {"sha256": _hash(token), "created": time.time()}
    p = _tokens_path()
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(tokens, indent=1))
    os.chmod(tmp, 0o600)
    tmp.replace(p)
    return token


def check_token(header: str | None) -> str | None:
    """The phone name for a valid "Bearer <token>" header, else None."""
    if not header or not header.startswith("Bearer "):
        return None
    got = _hash(header.removeprefix("Bearer ").strip())
    for name, t in load_tokens().items():
        if hmac.compare_digest(got, t["sha256"]):
            return name
    return None


# Disk helpers --------------------------------------------------------------------
def fsync_dir(d: Path) -> None:
    fd = os.open(d, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_durable(path: Path, data: bytes) -> None:
    """Write, fsync, rename, fsync the folder: on disk when this returns."""
    tmp = path.with_name(f".{path.name}.{secrets.token_hex(4)}.tmp")
    with open(tmp, "wb") as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    tmp.replace(path)
    fsync_dir(path.parent)


def read_wav(data: bytes) -> tuple[bytes, int]:
    """PCM frames and sample rate of a mono 16-bit WAV, or ValueError."""
    import io

    try:
        with wave.open(io.BytesIO(data)) as w:
            if w.getnchannels() != 1 or w.getsampwidth() != 2:
                raise ValueError("chunk must be mono 16-bit PCM")
            return w.readframes(w.getnframes()), w.getframerate()
    except (wave.Error, EOFError) as e:
        raise ValueError(f"not a WAV file: {e}") from e


# Store ---------------------------------------------------------------------------
class Conflict(Exception):
    pass


class Store:
    """The inbox on disk. One lock per recording keeps chunk writes and the final
    assembly of the same recording apart."""

    def __init__(self, root: Path | None = None) -> None:
        self.root = root or inbox_root()
        self.root.mkdir(parents=True, exist_ok=True)
        self._locks: dict[str, threading.Lock] = {}
        self._guard = threading.Lock()

    def lock(self, rid: str) -> threading.Lock:
        with self._guard:
            return self._locks.setdefault(rid, threading.Lock())

    def put_chunk(self, rid: str, n: int, sha: str, data: bytes, phone: str) -> dict:
        if hashlib.sha256(data).hexdigest() != sha:
            raise ValueError("sha256 does not match the body")
        pcm, rate = read_wav(data)
        d = self.root / rid
        with self.lock(rid):
            receipt_path = d / f"chunk-{n:05d}.json"
            if receipt_path.exists():
                old = json.loads(receipt_path.read_text())
                if old["sha256"] == sha:
                    return old  # a retry after a lost answer
                raise Conflict(f"chunk {n} already stored with another sha256")
            if (d / "done.json").exists():
                raise Conflict("recording is already complete")
            if shutil.disk_usage(self.root).free < MIN_FREE + len(data):
                raise OSError("desktop disk is nearly full")
            if not d.exists():
                d.mkdir()
                fsync_dir(self.root)
                write_durable(d / "owner.json", json.dumps({"phone": phone}).encode())
            self.check_owner(d, phone)
            write_durable(d / f"chunk-{n:05d}.wav", data)
            receipt = {
                "index": n,
                "sha256": sha,
                "bytes": len(data),
                "samples": len(pcm) // 2,
                "rate": rate,
                "phone": phone,
                "received": time.time(),
            }
            write_durable(receipt_path, json.dumps(receipt).encode())
            return receipt

    @staticmethod
    def check_owner(d: Path, phone: str) -> None:
        """A recording belongs to the phone that sent its first chunk."""
        owner = d / "owner.json"
        if owner.exists() and json.loads(owner.read_text())["phone"] != phone:
            raise Conflict("this recording belongs to another phone")

    @staticmethod
    def digest(manifest: dict) -> str:
        chunks = sorted((int(c["index"]), c["sha256"]) for c in manifest["chunks"])
        return hashlib.sha256(json.dumps(chunks).encode()).hexdigest()

    def state(self, rid: str) -> dict:
        d = self.root / rid
        chunks = {}
        if d.exists():
            for p in d.glob("chunk-*.json"):
                r = json.loads(p.read_text())
                chunks[str(r["index"])] = r["sha256"]
        done = d / "done.json"
        out: dict = {"id": rid, "chunks": chunks, "complete": done.exists()}
        if done.exists():
            j = json.loads(done.read_text())
            out["queued_as"] = j["queued_as"]
            out["manifest_sha256"] = j.get("manifest_sha256")
        return out

    def complete(self, rid: str, manifest: dict, phone: str = "") -> dict:
        d = self.root / rid
        listed = manifest.get("chunks") or []
        if not listed or len(listed) > MAX_CHUNKS:
            raise ValueError("manifest lists no chunks, or too many")
        indices = [int(c["index"]) for c in listed]
        if len(set(indices)) != len(indices):
            raise ValueError("manifest lists a chunk twice")
        with self.lock(rid):
            if not d.exists():
                return self.state(rid) | {"missing": sorted(indices), "mismatch": []}
            if phone:
                self.check_owner(d, phone)
            done = d / "done.json"
            if done.exists():
                if json.loads(done.read_text()).get("manifest_sha256") != self.digest(
                    manifest
                ):
                    raise Conflict("recording was completed with another manifest")
                self._finish_move(d)
                start_processing()  # harmless if it already ran
                return self.state(rid)
            # Every chunk the desktop holds must be in the manifest, or listed as one the
            # phone gave up on, so no audio is dropped by a partial manifest.
            stored = {int(p.stem.split("-")[1]) for p in d.glob("chunk-*.json")}
            excluded = {int(i) for i in manifest.get("excluded") or []}
            extra = sorted(stored - set(indices) - excluded)
            if extra:
                raise Conflict(
                    f"desktop holds chunks the manifest leaves out: {extra[:10]}"
                )
            need = sum(
                json.loads((d / f"chunk-{n:05d}.json").read_text())["bytes"]
                for n in stored
            )
            if shutil.disk_usage(self.root).free < MIN_FREE + need:
                raise OSError("desktop disk is nearly full")
            missing, wrong = [], []
            for c in listed:
                n = int(c["index"])
                r = d / f"chunk-{n:05d}.json"
                if not r.exists():
                    missing.append(n)
                elif json.loads(r.read_text())["sha256"] != c["sha256"]:
                    wrong.append(n)
            if missing or wrong:
                # The phone uploads these again and repeats the call.
                return self.state(rid) | {"missing": missing, "mismatch": wrong}
            write_durable(
                d / "manifest.json",
                json.dumps(manifest, indent=1, ensure_ascii=False).encode(),
            )
            name = self._build(d, rid, manifest)
            write_durable(
                done,
                json.dumps(
                    {
                        "queued_as": name,
                        "t": time.time(),
                        "manifest_sha256": self.digest(manifest),
                    }
                ).encode(),
            )
            self._finish_move(d)
        log.info("%s: complete, queued as %s", rid, name)
        start_processing()
        return self.state(rid)

    def _build(self, d: Path, rid: str, manifest: dict) -> str:
        """Join the chunks into one recording folder at d/build. Returns its queue name.

        Chunks of one segment are back to back, so they are joined by sample count, not
        by clock time. A new segment (after the mic was taken or the app was killed)
        starts at its own wall-clock time, so the gap stays a gap.
        """
        build = d / "build"
        if build.exists():
            shutil.rmtree(build)
        build.mkdir()
        start_ms = int(manifest["started_at_ms"])
        segments: dict[int, list[dict]] = {}
        for c in manifest["chunks"]:
            segments.setdefault(int(c.get("segment", 0)), []).append(c)
        end_s = 0.0
        for seg, chunks in sorted(segments.items()):
            chunks.sort(key=lambda c: int(c["index"]))
            seg_start_ms = int(chunks[0].get("segment_start_ms", start_ms))
            offset_s = max(0.0, (seg_start_ms - start_ms) / 1000)
            stem = f"room-{seg}-{int(offset_s * 1000):09d}"
            rate = None
            samples = 0
            with open(build / f"{stem}.pcm", "wb") as out:
                for c in chunks:
                    pcm, r = read_wav(
                        (d / f"chunk-{int(c['index']):05d}.wav").read_bytes()
                    )
                    if rate is None:
                        rate = r
                    elif r != rate:
                        raise ValueError(f"segment {seg} changes sample rate")
                    out.write(pcm)
                    samples += len(pcm) // 2
                out.flush()
                os.fsync(out.fileno())
            write_durable(
                build / f"{stem}.json",
                json.dumps(
                    {
                        "role": "room",
                        "node": seg,
                        "offset_s": offset_s,
                        "rate": rate,
                        "props": {"source": manifest.get("audio_source")},
                    },
                    indent=1,
                ).encode(),
            )
            end_s = max(end_s, offset_s + samples / (rate or 16000))
        t0 = start_ms / 1000
        meta = {
            "app": "room",
            "start": t0,
            "end": t0 + end_s,
            "inbox_id": rid,
            "phone": {
                k: manifest.get(k)
                for k in (
                    "device",
                    "app_version",
                    "audio_source",
                    "gaps",
                    "silenced",
                    "interrupted",
                )
                if manifest.get(k) is not None
            },
        }
        if manifest.get("title"):
            meta["title"] = str(manifest["title"])[:120]
        if manifest.get("speakers"):
            meta["speakers"] = int(manifest["speakers"])
        if manifest.get("language") in ("no", "en"):
            meta["language"] = manifest["language"]
        write_durable(
            build / "meta.json", json.dumps(meta, indent=2, ensure_ascii=False).encode()
        )
        fsync_dir(d)
        stamp = time.strftime("%Y-%m-%d_%H%M%S", time.localtime(t0))
        return f"{stamp}-room-{rid}"

    def _finish_move(self, d: Path) -> None:
        """Move d/build into the queue and drop the chunk copies. Safe to repeat."""
        build = d / "build"
        if build.exists():
            name = json.loads((d / "done.json").read_text())["queued_as"]
            queue = config.root() / ".queue"
            queue.mkdir(exist_ok=True)
            build.rename(queue / name)
            fsync_dir(queue)
            fsync_dir(d)
        for wav in d.glob("chunk-*.wav"):
            wav.unlink()

    def pending(self) -> list[dict]:
        """Recordings still arriving, for `meetrec status` and the tray."""
        out = []
        for d in sorted(self.root.iterdir()) if self.root.exists() else []:
            if not d.is_dir() or (d / "done.json").exists():
                continue
            receipts = list(d.glob("chunk-*.json"))
            last = max((p.stat().st_mtime for p in receipts), default=d.stat().st_mtime)
            out.append({"id": d.name, "chunks": len(receipts), "last": last})
        return out


def start_processing() -> None:
    subprocess.run(
        ["systemctl", "--user", "start", "--no-block", "meetrec-process.service"],
        check=False,
    )


# HTTP ----------------------------------------------------------------------------
ROUTE = re.compile(r"^/v1/recordings/([^/]+)(?:/(chunks)/(\d{1,6})|/(complete))?$")


def make_handler(store: Store):
    class Handler(BaseHTTPRequestHandler):
        server_version = "meetrec-inbox"
        protocol_version = "HTTP/1.1"
        # An idle or stalled connection gives up its thread after a minute.
        timeout = 60

        def reply(self, code: int, body: dict | None = None) -> None:
            data = json.dumps(body or {}).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

        def auth(self) -> str | None:
            phone = check_token(self.headers.get("Authorization"))
            if not phone:
                self.reply(401, {"error": "unknown token; pair the phone again"})
            return phone

        def body(self, limit: int) -> bytes | None:
            n = int(self.headers.get("Content-Length") or -1)
            if n < 0 or n > limit:
                self.reply(413, {"error": f"body must be 0 to {limit} bytes"})
                self.close_connection = True
                return None
            data = b""
            while len(data) < n:
                part = self.rfile.read(n - len(data))
                if not part:
                    break
                data += part
            if len(data) != n:
                self.close_connection = True
                return None
            return data

        def route(self) -> tuple[str, int | None, bool] | None:
            m = ROUTE.match(self.path.split("?", 1)[0])
            if not m or not ID_RE.match(m.group(1)):
                self.reply(404, {"error": "no such route"})
                return None
            n = int(m.group(3)) if m.group(2) else None
            return m.group(1), n, bool(m.group(4))

        def do_GET(self) -> None:
            if not self.auth():
                return
            if self.path == "/v1/ping":
                self.reply(
                    200,
                    {
                        "ok": True,
                        "api": API_VERSION,
                        "free_bytes": shutil.disk_usage(store.root).free,
                    },
                )
                return
            r = self.route()
            if r is None:
                return
            rid, n, complete = r
            if n is not None or complete:
                self.reply(405, {"error": "use PUT or POST"})
                return
            self.reply(200, store.state(rid))

        def do_PUT(self) -> None:
            phone = self.auth()
            if not phone:
                return
            r = self.route()
            if r is None:
                return
            rid, n, _ = r
            if n is None:
                self.reply(405, {"error": "PUT goes to /chunks/<n>"})
                return
            if store.root.joinpath(rid).exists():
                try:
                    store.check_owner(store.root / rid, phone)
                except Conflict as e:
                    self.reply(409, {"error": str(e)})
                    return
            sha = (self.headers.get("X-Sha256") or "").lower()
            if not SHA_RE.match(sha):
                self.reply(400, {"error": "X-Sha256 header missing or malformed"})
                return
            data = self.body(MAX_CHUNK)
            if data is None:
                return
            try:
                self.reply(200, store.put_chunk(rid, n, sha, data, phone))
            except Conflict as e:
                self.reply(409, {"error": str(e)})
            except ValueError as e:
                self.reply(422, {"error": str(e)})
            except OSError as e:
                log.warning("%s chunk %s: %s", rid, n, e)
                self.reply(507, {"error": str(e)})

        def do_POST(self) -> None:
            phone = self.auth()
            if not phone:
                return
            r = self.route()
            if r is None:
                return
            rid, _, complete = r
            if not complete:
                self.reply(405, {"error": "POST goes to /complete"})
                return
            data = self.body(MAX_MANIFEST)
            if data is None:
                return
            try:
                manifest = json.loads(data)
                self.reply(200, store.complete(rid, manifest, phone))
            except Conflict as e:
                self.reply(409, {"error": str(e)})
            except (ValueError, KeyError, TypeError) as e:
                self.reply(422, {"error": f"bad manifest: {e}"})
            except OSError as e:
                log.warning("%s complete: %s", rid, e)
                self.reply(507, {"error": str(e)})

        def log_message(self, format: str, *args) -> None:  # noqa: A002
            log.debug("%s " + format, self.address_string(), *args)

    return Handler


def tailnet_ip() -> str | None:
    try:
        out = subprocess.run(
            ["tailscale", "ip", "-4"], capture_output=True, text=True, timeout=5
        ).stdout.split()
    except (OSError, subprocess.TimeoutExpired):
        return None
    return out[0] if out else None


def bind_address() -> str | None:
    return config.load().get("inbox_bind") or tailnet_ip()


def serve() -> None:
    """Run the receiver. Waits for the tailnet address when it is not up yet."""
    store = Store()
    port = int(config.load().get("inbox_port", PORT))
    while True:
        host = bind_address()
        if host:
            try:
                srv = ThreadingHTTPServer((host, port), make_handler(store))
                break
            except OSError as e:
                log.warning("cannot listen on %s:%s yet (%s), retrying", host, port, e)
        else:
            log.warning("no tailnet address yet, retrying")
        time.sleep(10)
    srv.daemon_threads = True
    log.info("receiving room recordings on http://%s:%s", host, port)
    srv.serve_forever()


def pair_url() -> str:
    host = config.load().get("inbox_host") or bind_address() or "127.0.0.1"
    return f"http://{host}:{int(config.load().get('inbox_port', PORT))}"


def phone_command(action: str, name: str) -> None:
    """`meetrec phone pair|list|forget`."""
    if action == "list":
        for n, t in sorted(load_tokens().items()):
            made = time.strftime("%Y-%m-%d", time.localtime(t.get("created", 0)))
            print(f"{n} (paired {made})")
        return
    if action == "forget":
        tokens = load_tokens()
        if tokens.pop(name, None) is None:
            raise SystemExit(f"no phone named {name!r}")
        p = _tokens_path()
        p.write_text(json.dumps(tokens, indent=1))
        print(f"{name} can no longer upload")
        return
    token = new_token(name)
    from urllib.parse import quote

    link = f"meetrec://pair?url={quote(pair_url(), safe='')}&token={token}"
    print(
        f"Scan this with the meetrec app (Settings, Pair with desktop). Phone name: {name}"
    )
    if shutil.which("qrencode"):
        subprocess.run(["qrencode", "-t", "ansiutf8", "-m", "2", link], check=False)
    else:
        print("(install qrencode to show a QR code here)")
    print(f"Or type it in by hand:\n  Desktop: {pair_url()}\n  Token:   {token}")
    print("The token is shown only now. Pairing again makes a new one.")
