"""meetrec: record Slack huddles, Google Meet and Teams calls, transcribe them with names."""

from __future__ import annotations

import argparse
import json
import logging
import shutil
import time
from pathlib import Path

from . import config


def main() -> None:
    ap = argparse.ArgumentParser(prog="meetrec", description=__doc__)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("watch", help="run the recorder daemon (meetrec.service runs this)")
    sub.add_parser(
        "process-queue", help="transcribe every finished recording in the queue"
    )
    p = sub.add_parser("process", help="transcribe one recording folder")
    p.add_argument("dir", type=Path)
    p = sub.add_parser(
        "label", help='name speakers in a transcript: S1="Kari Nordmann"'
    )
    p.add_argument("dir", type=Path)
    p.add_argument("assignments", nargs="+", metavar="SPEAKER=NAME")
    p.add_argument(
        "--unsure",
        action="append",
        default=[],
        metavar="SPEAKER",
        help="name this speaker but do not save the voice (repeatable)",
    )
    p = sub.add_parser("redo", help="transcribe a finished call again from its audio")
    p.add_argument("dir", type=Path)
    p.add_argument(
        "--lang",
        choices=["no", "en"],
        help="transcribe every turn in this language (skip language detection)",
    )
    p = sub.add_parser(
        "merge", help="join recordings of one call (left and rejoined) into one"
    )
    p.add_argument("dirs", type=Path, nargs="+")
    p = sub.add_parser("voices", help="list or remove stored voiceprints")
    p.add_argument("--forget", metavar="NAME", help="delete one person's voiceprints")
    p.add_argument(
        "--enroll-me",
        nargs="?",
        const=10,
        type=int,
        metavar="CALLS",
        help="learn your own voice from the mic track of recent calls (default 10)",
    )
    sub.add_parser("status", help="show recordings in progress, queued and failed")
    sub.add_parser(
        "inbox", help="receive room recordings from the phone (meetrec-inbox.service)"
    )
    p = sub.add_parser("phone", help="pair the phone app with this desktop")
    p.add_argument("action", choices=["pair", "list", "forget"])
    p.add_argument("--name", default="phone", help="a name for this phone")
    sub.add_parser("tray", help="tray icon with recording status and live transcript")
    p = sub.add_parser(
        "live", help="live transcript for one recording (the recorder runs this)"
    )
    p.add_argument("dir", type=Path)
    args = ap.parse_args()

    logging.basicConfig(
        level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s"
    )
    if args.cmd == "watch":
        from . import watch

        watch.main()
    elif args.cmd == "process-queue":
        from . import process

        process.process_queue()
    elif args.cmd == "process":
        from . import process

        print(process.process(args.dir))
    elif args.cmd == "tray":
        from . import tray

        tray.main()
    elif args.cmd == "live":
        from . import live

        live.run(args.dir)
    elif args.cmd == "redo":
        from . import process

        print(process.redo(args.dir.resolve(), args.lang))
    elif args.cmd == "merge":
        from . import process

        print(process.merge([d.resolve() for d in args.dirs]))
    elif args.cmd == "label":
        from . import process

        pairs = dict(a.split("=", 1) for a in args.assignments)
        process.relabel(args.dir, pairs, frozenset(args.unsure))
        print(args.dir / "transcript.md")
    elif args.cmd == "inbox":
        from . import inbox

        inbox.serve()
    elif args.cmd == "phone":
        from . import inbox

        inbox.phone_command(args.action, args.name)
    elif args.cmd == "voices":
        from . import voices

        if args.enroll_me:
            from . import process

            n = process.enroll_me(args.enroll_me)
            print(f"learned your voice from {n} calls")
        lib = voices.load()
        if args.forget:
            lib.pop(args.forget, None)
            voices.save(lib)
        for name, person in sorted(lib.items()):
            doms = voices.domains(person)
            print(
                f"{name}: {doms.count('call')} call samples, {doms.count('room')} room samples"
            )
    elif args.cmd == "status":
        root = config.root()
        for state in (".recording", ".queue", ".failed"):
            d = root / state
            items = sorted(d.iterdir()) if d.exists() else []
            print(f"{state.lstrip('.')}: {len(items)}")
            for i in items:
                meta = i / "meta.json"
                app = json.loads(meta.read_text()).get("app") if meta.exists() else "?"
                size = sum(f.stat().st_size for f in i.iterdir()) / 1e6
                print(f"  {i.name} ({app}, {size:.1f} MB)")
        from . import inbox

        arriving = inbox.Store().pending()
        print(f"arriving from the phone: {len(arriving)}")
        for a in arriving:
            ago = (time.time() - a["last"]) / 60
            print(f"  {a['id']} ({a['chunks']} chunks, last {ago:.0f} min ago)")
        print(f"disk free: {shutil.disk_usage(root).free / 1e9:.0f} GB")


if __name__ == "__main__":
    main()
