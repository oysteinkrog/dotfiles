"""Tests for ~/bin/wine-test-prefix-prune, on made-up folders only."""

import ctypes
import json
import mmap
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time

NEW = os.path.join(
    os.path.dirname(os.path.realpath(__file__)), "wine-test-prefix-prune"
)
TOP = tempfile.mkdtemp(
    prefix="prune-test-",
    dir=os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"),
)
LIVE = f"/run/user/{os.getuid()}/jobd.state/jobd.db"
bad = 0


def make(base, names):
    os.makedirs(base + "/motioncatalyst/drive_c")
    with open(base + "/motioncatalyst/drive_c/shared.mp4", "w") as h:
        h.write("shared video")
    old = time.time() - 5 * 86400
    for n in names:
        p = f"{base}/motioncatalyst-tests-{n}"
        os.makedirs(p + "/drive_c")
        for f in (
            "system.reg",
            "user.reg",
            "userdef.reg",
            ".update-timestamp",
            "drive_c/data.bin",
        ):
            with open(f"{p}/{f}", "w") as h:
                h.write("x" * 5000)
            os.utime(f"{p}/{f}", (old, old))


def run(base, *args, **env):
    e = dict(os.environ, WTPP_BASE=base, WTPP_LOGDIR=base + "-log", **env)
    t = time.time()
    r = subprocess.run(
        ["bash", NEW, *args], env=e, capture_output=True, text=True, timeout=100
    )
    return r.stdout + r.stderr, r.returncode, time.time() - t


def check(what, ok, extra=""):
    global bad
    bad += not ok
    print(("ok    " if ok else "FAIL  ") + what + (("  " + extra) if extra else ""))


def there(base, n):
    return os.path.isdir(f"{base}/motioncatalyst-tests-{n}")


# 1. Nothing open: removed. Open file, cwd, mapped file, keep file, WINEPREFIX, fresh: kept.
b = TOP + "/a"
make(b, ["zz1free", "zz1open", "zz1cwd", "zz1map", "zz1keep", "zz1env", "zz1fresh"])
P = b + "/motioncatalyst-tests-"
open(P + "zz1keep/.keep", "w").close()
os.utime(P + "zz1fresh/user.reg")
h_open = open(P + "zz1open/drive_c/data.bin")
p_cwd = subprocess.Popen(["sleep", "90"], cwd=P + "zz1cwd/drive_c")
fd = os.open(P + "zz1map/drive_c/data.bin", os.O_RDONLY)
libc = ctypes.CDLL(None, use_errno=True)  # mmap.mmap() would keep a copy of the fd open
libc.mmap.restype = ctypes.c_void_p
libc.mmap.argtypes = (
    [ctypes.c_void_p, ctypes.c_size_t] + [ctypes.c_int] * 3 + [ctypes.c_long]
)
m = libc.mmap(None, 4096, mmap.PROT_READ, mmap.MAP_PRIVATE, fd, 0)
assert m not in (None, ctypes.c_void_p(-1).value)
os.close(fd)
p_env = subprocess.Popen(["sleep", "90"], env=dict(os.environ, WINEPREFIX=P + "zz1env"))
stop = threading.Event()


def churn():  # processes that end while the script looks
    while not stop.is_set():
        subprocess.run(["true"])


threads = [threading.Thread(target=churn) for _ in range(3)]
[t.start() for t in threads]
out, rc, sec = run(b)
stop.set()
[t.join() for t in threads]
print(out)
check("script ends with 0 while processes come and go", rc == 0, f"{sec:.1f} s")
check("nothing open: removed", not there(b, "zz1free"))
for n, word in (
    ("zz1open", "open file"),
    ("zz1cwd", "cwd"),
    ("zz1map", "mapped file"),
    ("zz1keep", ".keep"),
    ("zz1env", "WINEPREFIX of pid"),
    ("zz1fresh", "changed"),
):
    line = [l for l in out.splitlines() if n in l]
    check(f"{n}: kept, reason '{word}'", there(b, n) and any(word in l for l in line))
p_cwd.terminate()
p_env.terminate()
h_open.close()

# 2. Without root some processes cannot be read: everything stays.
b = TOP + "/b"
make(b, ["zz2free"])
out, rc, sec = run(b, WTPP_NO_SUDO="1")
check("unreadable process: kept", there(b, "zz2free") and "cannot be read" in out)

# 3. A waiting job that names the prefix only in its environment keeps it.
b = TOP + "/c"
make(b, ["zz3job", "zz3job-other"])
db = TOP + "/copy.db"
src = sqlite3.connect(f"file:{LIVE}?mode=ro", uri=True, timeout=10)
dst = sqlite3.connect(db)
dst.execute("create table requests (id, argv, cwd, env, keys, state)")
for r in src.execute("select id, state from requests"):
    dst.execute("insert into requests values (?, '[]', '/', '{}', '[]', ?)", r)
dst.execute(
    "insert into requests values ('1-1-testjob', '[]', '/', ?, '[]', 'waiting')",
    (json.dumps({"WINEPREFIX": b + "/motioncatalyst-tests-zz3job"}),),
)
dst.commit()
dst.close()
out, rc, sec = run(b, WTPP_DB=db)
check(
    "prefix in a waiting job's environment: kept",
    there(b, "zz3job") and "1-1-testjob" in out,
)
check("longer name that only starts the same: removed", not there(b, "zz3job-other"))

# 4. No database, or an old one: nothing is removed.
b = TOP + "/d"
make(b, ["zz4free"])
out, rc, _ = run(b, WTPP_DB=TOP + "/none.db")
check("no database: ABORT", there(b, "zz4free") and rc == 1 and "ABORT" in out)
stale = (
    TOP + "/stale.db"
)  # knows none of the waiting jobs; needs at least one in the live queue
s = sqlite3.connect(stale)
s.execute("create table requests (id, argv, cwd, env, keys, state)")
s.commit()
s.close()
out, rc, _ = run(b, WTPP_DB=stale)
check("old database: ABORT", there(b, "zz4free") and rc == 1 and "ABORT" in out)

# 5. Dry run removes nothing.
out, rc, _ = run(b, "--dry-run")
check("dry run: kept, 'would remove'", there(b, "zz4free") and "would remove" in out)

# 6. The media check: only a prefix whose videos and databases are all in the shared one may go.
b = TOP + "/e"
make(b, ["zz6same", "zz6video", "zz6db", "zz6beside"])
P = b + "/motioncatalyst-tests-"
for n, name, text in (
    ("zz6same", "copy.mp4", "shared video"),
    ("zz6video", "Some Person.mp4", "another video"),
    ("zz6db", "x.sqlite3", "written by a test"),
):
    with open(f"{P}{n}/drive_c/{name}", "w") as h:
        h.write(text)
with open(P + "zz6beside/v.mp4", "w") as h:
    h.write("another video")
out, rc, _ = run(b, "--dry-run")
check("dry run names the media check", "zz6video: media check: differs" in out)
out, rc, _ = run(b)
check("same video as the shared prefix: removed", not there(b, "zz6same"))
check("a video of its own: kept", there(b, "zz6video"))
check("a video beside drive_c: kept", there(b, "zz6beside"))
check("a database of its own: kept", there(b, "zz6db") and "media check: db-only" in out)
check("no file name in the log", "Person" not in out)

# 7. Without the shared prefix nothing can be compared, so everything stays.
b = TOP + "/f"
make(b, ["zz7free"])
shutil.rmtree(b + "/motioncatalyst")
out, rc, _ = run(b)
check("no shared prefix: kept", there(b, "zz7free") and "gave no answer" in out)

shutil.rmtree(TOP)
print("FAILED" if bad else "ALL OK", bad)
sys.exit(bool(bad))
