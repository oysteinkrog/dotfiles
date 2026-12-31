"""Tests ee-backup-all on made-up stores in a new folder. No real store is used."""
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import pathlib
import subprocess
import sys
import tempfile

S = str(pathlib.Path(__file__).resolve().parent / "ee-backup-all")
loader = importlib.machinery.SourceFileLoader("eebk", S)
sys.dont_write_bytecode = True
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("eebk", loader))
loader.exec_module(m)
T = pathlib.Path(tempfile.mkdtemp(prefix="eebktest-", dir="/var/tmp"))
bad = 0


def ok(name, got, want):
    global bad
    print("ok  " if got == want else "FAIL", name, "" if got == want else f": got {got!r}, want {want!r}")
    bad += got != want


def ee(*args):
    return subprocess.run(["ee", *args, "--json"], capture_output=True, text=True).returncode


def run(*args, path=None):
    env = dict(os.environ, PATH=f"{path}:{os.environ['PATH']}") if path else None
    r = subprocess.run([sys.executable, S, "--root", str(T), "--keep", "2", *args], capture_output=True, text=True, env=env)
    return r.returncode, r.stdout


def copies(n):
    return {p.name for p in (T / n / ".ee/backups").glob("bk_*")}


def listed(n):
    return json.loads((T / n / m.LEDGER).read_text())


for n in ("one", "two"):
    (T / n).mkdir()
    ee("init", "--workspace", str(T / n))
    ee("remember", "--workspace", str(T / n), f"Call +47 123 45 678 about run 1796903496, a made-up line for {n}")
ee("backup", "create", "--workspace", str(T / "one"), "--label", m.LABEL, "--redaction", "none")
by_hand = copies("one")
ok("three runs end with 0", [run()[0] for _ in range(3)], [0, 0, 0])
ok("two good copies stay, and the one made by hand", copies("one"), by_hand | set(listed("one")))
ok("two copies are listed", (len(listed("one")), len(listed("two"))), (2, 2))
ok("the number in the text is in the copy",
   "+47 123 45 678" in (T / "two/.ee/backups" / listed("two")[-1] / "records.jsonl").read_text(), True)

# A store that moved: a memory under the former folder is in no copy of ee, so the copy is not good
# until the same text also stands under the folder of today.
(T / "moved").mkdir()
ee("init", "--workspace", str(T / "moved"))
ee("remember", "--workspace", str(T / "moved"), "A made-up line that was taken over")
con = m.sqlite3.connect(T / "moved/.ee/ee.db")
con.execute("pragma foreign_keys = off")
now = con.execute("select * from workspaces").fetchone()
names = [d[1] for d in con.execute("pragma table_info(workspaces)")]
con.execute(f"insert into workspaces values ({','.join('?' * len(now))})",
            [{"id": "wsp_00000000000000000000000000", "path": "/former/moved"}.get(n, v) for n, v in zip(names, now)])
row = con.execute("select * from memories").fetchone()
cols = [d[1] for d in con.execute("pragma table_info(memories)")]
for mid, text in (("mem_00000000000000000000000001", "A made-up line that was taken over"), ("mem_00000000000000000000000002", "Only under the former folder")):
    con.execute(f"insert into memories values ({','.join('?' * len(row))})",
                [{"id": mid, "logical_id": mid, "content": text, "workspace_id": "wsp_00000000000000000000000000"}.get(n, v) for n, v in zip(cols, row)])
con.commit()
con.close()
got = m.memories(T / "moved")
ok("moved store: the taken over text counts once, the other one still counts",
   sorted(got.values()), ["A made-up line that was taken over", "Only under the former folder"])
ok("moved store: the id of today is the one that counts", "mem_00000000000000000000000001" in got, False)
m.shutil.rmtree(T / "moved")

# An ee program that writes in the store: a stand-in with that name and those arguments.
p = subprocess.Popen(["ee", "-c", "import time; time.sleep(60)", "remember", "--workspace", str(T / "two")],
                     executable=sys.executable)
rc, out = run()
p.terminate()
p.wait()
ok("a store in use is skipped, the other goes on", (rc, "two: skipped" in out, "one: ok" in out), (1, True, True))

# A copy with a hidden text, as ee made it with "minimal". It must not push out a good copy.
real = subprocess.run(["sh", "-c", "command -v ee"], capture_output=True, text=True).stdout.strip()
(T / "fake").mkdir()
(T / "fake/ee").write_text(f"""#!{sys.executable}
import json, pathlib, subprocess, sys
r = subprocess.run([{real!r}, *sys.argv[1:]], capture_output=True, text=True)
f = pathlib.Path(json.loads(r.stdout)["data"]["recordsPath"])
f.write_text(f.read_text().replace("a made-up line", "[REDACTED]"))
print(r.stdout)
""")
(T / "fake/ee").chmod(0o755)
good, n = listed("two"), len(copies("two"))
res = [run("--only", "two", path=T / "fake") for _ in range(3)]
ok("three bad copies fail", [(rc, "1 of 1 memories" in out) for rc, out in res], [(1, True)] * 3)
ok("the good copies stay and the bad ones are not listed", (listed("two"), set(good) <= copies("two"), len(copies("two"))),
   (good, True, n + 3))

digest = lambda: [hashlib.sha256(f.read_bytes()).hexdigest() for f in sorted((T / "two/.ee").glob("ee.db*")) if f.name in ("ee.db", "ee.db-wal")]
a = digest()
ok("reading finds the memory", len(m.memories(T / "two")), 1)
ok("reading changes neither the database nor its log", digest(), a)
ok("ee still saves after the reading", ee("remember", "--workspace", str(T / "two"), "a second made-up line"), 0)
ok("the next good run lists 2 memories", (lambda r: (r[0], "2 memories" in r[1]))(run("--only", "two")), (0, True))

(T / "out").mkdir()
(T / "one/.ee/backups").rename(T / "out/b")
(T / "one/.ee/backups").symlink_to(T / "out/b")
n = len(list((T / "out/b").iterdir()))
rc, out = run("--only", "one")
ok("a link out of the folder: nothing is made or removed", (rc, "one: skipped" in out, len(list((T / "out/b").iterdir()))), (1, True, n))

(T / "broken/.ee").mkdir(parents=True)
(T / "broken/.ee/ee.db").write_text("no database")
rc, out = run()
ok("a broken store fails, the others go on", (rc, "broken: FAILED" in out, "two: ok" in out), (1, True, True))

r = T / "r.jsonl"
r.write_text("\n".join(json.dumps({"schema": "ee.export.memory.v1", "memory_id": i, "content": c})
                       for i, c in (("a", "x"), ("b", "[REDACTED]"), ("d", "old"), ("e", "new"))))
with r.open("a") as f:
    f.write("\n" + json.dumps({"schema": "ee.export.memory.v1", "memory_id": "added", "content": "[REDACTED]"}))
before = {"a": "x", "b": "y", "c": "z", "d": "old", "e": "old", "gone": "q"}
after = {"a": "x", "b": "y", "c": "z", "d": "new", "e": "new", "added": "q"}
ok("hidden and missing are found, changes during the copy are allowed", m.differences(before, after, r), (3, False))


def fails(f, *a):
    try:
        f(*a)
    except (ValueError, OSError) as e:
        return type(e).__name__
    return None


def copy_of(**texts):
    f = T / "small.jsonl"
    f.write_text("\n".join(json.dumps({"schema": "ee.export.memory.v1", "memory_id": i, "content": c}) for i, c in texts.items()))
    return f


ok("a memory that the store never had is wrong", m.differences({"a": "x"}, {"a": "x"}, copy_of(a="x", z="[REDACTED]")), (1, False))
ok("an empty text for a new memory is wrong", m.differences({"a": "x"}, {"a": "x", "n": "y"}, copy_of(a="x", n=None)), (1, False))
ok("a new memory with its text is right", m.differences({"a": "x"}, {"a": "x", "n": "y"}, copy_of(a="x", n="y")), (0, True))
ok("a copy without both sides of a change is not exact", m.differences({"a": "x"}, {"b": "y"}, copy_of()), (0, False))
real, n = m.memories(T / "two"), listed("two")
states, real_memories = [dict(real, gone="q"), dict(real, added="w")], m.memories
m.memories = lambda db: states.pop(0)
sys.argv = [S, "--root", str(T), "--keep", "1", "--only", "two"]
ok("the store changes during the copy: not counted, nothing removed, exit 1",
   (m.main(), listed("two"), set(n) <= copies("two")), (1, n, True))
m.memories = real_memories
r.write_text((r.read_text() + "\n") * 2)
ok("a memory that is twice in the copy is an error", fails(m.differences, before, after, r), "ValueError")
class Good:
    returncode, stdout = 0, '{"data": {"status": "verified"}}'


W = T / "ledger"
real_run, m.subprocess.run = subprocess.run, lambda *a, **k: Good
B = [f"bk_{c * 26}" for c in "ABCD"]
for b in B:
    (W / ".ee/backups" / b).mkdir(parents=True)
have = lambda: sorted(p.name[3] for p in (W / ".ee/backups").iterdir())
(W / m.LEDGER).write_text(json.dumps([B[0], B[0]]))
ok("a list with one id twice removes nothing", (fails(m.keep_newest, W, B[1], 2), have()), ("ValueError", list("ABCD")))
(W / m.LEDGER).write_text(json.dumps({B[0]: 1, B[1]: 1, B[2]: 1}))
ok("a list of the wrong kind removes nothing", (fails(m.keep_newest, W, B[3], 1), have()), ("ValueError", list("ABCD")))
(W / m.LEDGER).write_text(json.dumps([B[0], B[1]]))
ok("a new copy that is on the list already removes nothing", (fails(m.keep_newest, W, B[1], 1), have()), ("ValueError", list("ABCD")))


def refuse(p):
    raise PermissionError("no")


real_rmtree, m.shutil.rmtree = m.shutil.rmtree, refuse
ok("a removal that fails is an error, and the copy stays on the list",
   (fails(m.keep_newest, W, B[2], 2), json.loads((W / m.LEDGER).read_text())), ("PermissionError", B[:3]))
m.shutil.rmtree = real_rmtree
ok("the next run removes it", (m.keep_newest(W, B[3], 2), have()), (2, ["C", "D"]))
(W / m.LEDGER).write_text(json.dumps([B[0], B[2]]))
ok("a listed copy that is gone is an error, and nothing is removed",
   (fails(m.keep_newest, W, B[3], 1), have(), json.loads((W / m.LEDGER).read_text())), ("ValueError", ["C", "D"], [B[0], B[2]]))
(T / "elsewhere.json").write_text("[]")
(W / m.LEDGER).unlink()
(W / m.LEDGER).symlink_to(T / "elsewhere.json")
ok("a list that is a link is refused", (fails(m.keep_newest, W, B[2], 1), (T / "elsewhere.json").read_text()), ("ValueError", "[]"))
m.subprocess.run = real_run
g = listed("two")
rec = T / "two/.ee/backups" / g[-1] / "records.jsonl"
rec.write_text(rec.read_text().replace("made-up", "damaged"))
have2 = copies("two")
rc, out = run("--only", "two")
ok("a damaged older copy: nothing is removed", (rc, "is damaged" in out, have2 <= copies("two")), (1, True, True))
os.truncate(T / "two/.ee/ee.db", 8192)
rc = ee("backup", "restore", g[0], "--workspace", str(T / "two"), "--side-path", str(T / "side"))
ok("a broken database is restored from a copy", (rc, set(m.memories(T / "side").values()) >=
   {"Call +47 123 45 678 about run 1796903496, a made-up line for two"}), (0, True))
with open(T / "two/ee-backups.lock", "w") as lock:
    m.fcntl.flock(lock, m.fcntl.LOCK_EX)
    n = len(copies("two"))
    rc, out = run("--only", "two")
ok("a second run at the same time makes no copy", (rc, "two: FAILED, BlockingIOError" in out, len(copies("two"))), (1, True, n))
print("bad:", bad)
sys.exit(bool(bad))
