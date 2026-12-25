import json
import os
import shutil
import tempfile
import subprocess
import sys
from pathlib import Path

HOOK = os.environ.get("BUILD_GUARD_HOOK") or str(
    Path(__file__).with_name("build-guard.sh")
)
HOME = str(Path.home())
CWD = f"{HOME}/src/frankenterm"
MONO = f"{HOME}/work/desktop/master"

B, W, OK = "block", "warn", "allow"

# Wrapper scripts for the bare systemd-run cases (2026-11-06).
FIX = tempfile.mkdtemp(prefix="build-guard-test-", dir="/var/tmp/claude")
for name, body in (
    ("runmc.sh", "#!/usr/bin/env bash\nexport WINEDEBUG=fixme-all\nexec wine MotionCatalyst.exe -d 'Z:\\x'\n"),
    ("queued.sh", "#!/usr/bin/env bash\nexec job submit --class app-run -- wine MotionCatalyst.exe\n"),
    ("indirect.sh", "#!/bin/sh\nset -e\nif true; then\n  wine64 foo.exe\nfi\n"),
    ("echoes.sh", "#!/bin/sh\necho starting wine and cargo build\nexec python3 x.py\n"),
    ("plain.sh", "#!/usr/bin/env bash\n# not wine, not cargo build\nexec python3 -m http.server\n"),
):
    Path(FIX, name).write_text(body)

# (command, cwd, expected)
cases = [
    # --- wrapped builds: allowed, no warning ---
    ("heavy-build cargo test -p mux --lib", CWD, OK),
    ("heavy-build cargo build --release", CWD, OK),
    ("cd ~/src/frankenterm && heavy-build cargo clippy --all-targets", CWD, OK),
    (
        'flock -w 7200 "$XDG_RUNTIME_DIR/heavy-build.lock" systemd-run --user --scope '
        "--slice=builds.slice -p MemoryMax=18G env CARGO_BUILD_JOBS=8 cargo test",
        CWD,
        OK,
    ),
    ("CARGO_TARGET_DIR=/var/tmp/claude/ft-x heavy-build cargo test", CWD, OK),
    ("heavy-build localbuild build frankenterm", CWD, OK),
    # --- bare systemd-run around a build, Wine or MC: blocked (2026-11-06) ---
    (f"systemd-run --user --unit lane17078-runmc --collect {FIX}/runmc.sh", CWD, B),
    (f"systemd-run --user --unit=x bash {FIX}/runmc.sh", CWD, B),
    ("systemd-run --user --unit x --same-dir wine MotionCatalyst.exe", CWD, B),
    ("systemd-run --user --unit=x --collect -E WINEPREFIX=/p wine64 foo.exe", CWD, B),
    ("systemd-run --user --scope --slice=builds.slice nice -n 10 cargo build --release", CWD, B),
    ("systemd-run --user --scope -p MemoryMax=8G tools/wine/run-tests.sh X", MONO, B),
    ("systemd-run --user --unit=x bash -c 'cd src && dotnet test X.csproj'", CWD, B),
    ("systemd-run --user --unit=x ~/work/desktop/master/tools/wine/headless-mc.sh start one", CWD, B),
    ("systemd-run --user --unit=x -- ninja -C build", CWD, B),
    ("systemd-run --user --unit=x cmake --build build", CWD, B),
    ("timeout 600 systemd-run --user --scope ./build.sh test", CWD, B),
    ("cd /var/tmp && systemd-run --user --unit=x --collect MotionCatalyst-cli.exe import-takes", CWD, B),
    ("systemd-run --user --unit=x bash -c 'echo heavy-build ok; exec wine foo.exe'", CWD, B),
    ("systemd-run --user --unit=x cargo +stable build", CWD, B),
    ("systemd-run --user --unit=x cargo --offline build", CWD, B),
    (f"systemd-run --user --unit=x --working-directory={FIX} bash runmc.sh", CWD, B),
    (f"systemd-run --user --unit=x {FIX}/indirect.sh", CWD, B),
    ("systemd-run --user --scope --slice=builds.slice python3 /k/tools/qa/hive/take_driven_rig.py launch --take-index 0 x /h", CWD, B),
    ("systemd-run --user --unit=x python3 tools/wine/headless-mc.py start one", CWD, B),
    # --- systemd-run that goes through the queue, or runs no build: allowed ---
    ("systemd-run --user --scope python3 /k/tools/qa/hive/take_driven_rig.py list", CWD, OK),
    ("systemd-run --user --unit=x job submit --class app-run -- python3 take_driven_rig.py launch x", CWD, OK),
    ("python3 tools/qa/hive/take_driven_rig.py launch x", CWD, OK),
    ("systemd-run --user --scope printf '%s\\n' wine", CWD, OK),
    (f"systemd-run --user --unit=x {FIX}/echoes.sh", CWD, OK),
    ("systemd-run --user --unit=hb-x --collect --same-dir heavy-build cargo test", CWD, OK),
    (
        "systemd-run --user --unit=hb-t-1 --collect --same-dir --quiet -E PATH -E HOME "
        """bash -c 'heavy-build "$@" > "$0.log" 2>&1; echo $? > "$0.exit"' "$d/run" cargo test""",
        CWD,
        OK,
    ),
    (f"systemd-run --user --unit=x job submit --class app-run -- {FIX}/runmc.sh", CWD, OK),
    (f"systemd-run --user --unit=x {FIX}/queued.sh", CWD, OK),
    (f"systemd-run --user --unit=x {FIX}/plain.sh", CWD, OK),
    ("systemd-run --user --slice=builds.slice --scope nice -n 10 ffmpeg -i a.mp4 b.mp4", CWD, OK),
    ("systemd-run --user --slice=builds.slice --scope nice -n 10 python3 render.py", CWD, OK),
    ("systemd-run --user --scope -p MemoryMax=4G python3 -m pytest", CWD, OK),
    (f"systemd-run --user --unit=x {FIX}/runmc.sh # noqa: build-guard", CWD, OK),
    ('echo "systemd-run --user --unit=x wine foo.exe"', CWD, OK),
    # found by reading, 2026-12-25: the file name was read as a program
    ("systemd-run --user --unit=x tail -F /var/tmp/claude/headless-mc.log", CWD, OK),
    ("systemd-run --user --unit=x nice -n 5 tools/wine/headless-mc.sh start one", CWD, B),
    # a # inside a word is no comment
    ("cargo test fix#12 --target-dir /tmp/t", CWD, B),
    # a folder in a variable: judged by the folder the command runs in
    ('git clone https://github.com/foo/bar.git "$D/bar"', "/tmp/scratch", B),
    ('git -C "$R" clone https://github.com/foo/bar.git', "/tmp/scratch", B),
    ('git clone https://github.com/foo/bar.git "$D/bar"', CWD, OK),
    ("git worktree add --help", "/tmp/scratch", OK),
    ("systemctl --user status jobd", CWD, OK),
    ("journalctl --user -u lane17078-runmc -n 20", CWD, OK),
    # --- light cargo commands: allowed, no warning ---
    ("cargo fmt", CWD, OK),
    ("cargo fmt --check", CWD, OK),
    ("cargo metadata --format-version 1 | jq .", CWD, OK),
    ("cargo tree -p mux", CWD, OK),
    ("cargo add serde", CWD, OK),
    ("cargo update -p foo", CWD, OK),
    ("cargo --version", CWD, OK),
    ("cargo test --help", CWD, OK),
    ("cargo install --list", CWD, OK),
    ("cargo run -- --help", CWD, OK),
    ("cargo nextest list", CWD, OK),
    ("cargo clean", CWD, OK),
    ("dotnet --info", CWD, OK),
    ("dotnet tool list", CWD, OK),
    # --- quoted mentions and heredocs: allowed ---
    (
        'br update x --description "run cargo test with CARGO_BUILD_BUILD_DIR=/x"',
        CWD,
        OK,
    ),
    ('git commit -m "cargo test now uses heavy-build" -- a.rs', CWD, OK),
    (
        "cat <<'EOF'\ncargo test\nCARGO_BUILD_BUILD_DIR=/var/tmp/x cargo build\nEOF",
        CWD,
        OK,
    ),
    ("rg 'cargo build' ~/src", CWD, OK),
    ("echo cargo test", CWD, OK),
    # --- unwrapped heavy builds: warned, not blocked ---
    ("cargo test", CWD, W),
    ("cargo +nightly test -p mux", CWD, W),
    ("cargo b --release", CWD, W),
    ("cd ~/src/frankenterm && cargo check", CWD, W),
    ("env FOO=1 cargo test", CWD, W),
    ("nice -n 5 cargo build", CWD, W),
    ("timeout 600 cargo test", CWD, W),
    ("(cargo test)", CWD, W),
    ("rustup run nightly cargo clippy", CWD, W),
    ("CARGO_TARGET_DIR=/var/tmp/claude/ft-x cargo test", CWD, W),
    ("dotnet build Foo.sln", CWD, W),
    ("dotnet test", CWD, W),
    ("dotnet run -- /var/tmp/x", CWD, W),
    ("timeout 600 dotnet run -- /var/tmp/x 2>&1 | tail -80", CWD, W),
    ("cd /var/tmp/claude/x && dotnet build -nodeReuse:false --no-restore", CWD, W),
    ("heavy-build dotnet run -- /var/tmp/x", CWD, OK),
    ("heavy-build dotnet build Foo.sln", CWD, OK),
    ("./build.cmd build", CWD, W),
    # --- build dir overrides: blocked ---
    ("CARGO_BUILD_BUILD_DIR=/var/tmp/x cargo test", CWD, B),
    ("env CARGO_BUILD_BUILD_DIR=/var/tmp/x cargo test", CWD, B),
    ("export CARGO_BUILD_BUILD_DIR=/var/tmp/x", CWD, B),
    ("heavy-build env CARGO_BUILD_BUILD_DIR=/var/tmp/x cargo test", CWD, B),
    ("cargo test --config 'build.build-dir=\"/var/tmp/x\"'", CWD, B),
    # --- localbuild's own build dir: allowed ---
    ('export CARGO_BUILD_BUILD_DIR="$HOME/.cache/build/cass/target"', CWD, OK),
    # --- /tmp: blocked ---
    ("git clone https://github.com/foo/bar.git /tmp/bar", CWD, B),
    ("gh repo clone foo/bar /tmp/bar", CWD, B),
    ("git -C ~/work/ifkb worktree add --detach /tmp/x HEAD", CWD, B),
    ("cd /tmp/x && cargo build", CWD, B),
    ("cargo build", "/tmp/scratch", B),
    ("heavy-build cargo build", "/tmp/scratch", OK),
    ("cargo test --target-dir /tmp/t", CWD, B),
    # --- /var/tmp: allowed ---
    ("git -C ~/work/ifkb worktree add --detach /var/tmp/claude/x HEAD", CWD, OK),
    ("git clone https://github.com/foo/bar.git /var/tmp/claude/bar", CWD, OK),
    # --- monorepo lanes outside grove: blocked ---
    ("git -C ~/work/desktop/master worktree add ~/lane-wt/x", CWD, B),
    ("git worktree add -b lane-x ~/lane-wt/x HEAD", MONO, B),
    ("git -C ~/work/desktop/master worktree add /var/tmp/claude/x", CWD, B),
    # --- monorepo lanes inside grove's work_dir: left to grove-worktree-guard ---
    ("git -C ~/work/desktop/master worktree add ~/work/desktop/.scratch/x", CWD, OK),
    # --- CPU pinning, realtime and busy loops: warned, not blocked ---
    ("taskset -c 30,31 ./run-tests.sh", CWD, W),
    ("taskset -a -p 0x3 1234", CWD, W),
    ("for i in $(seq 40); do taskset -c 30 sh -c 'while :; do :; done' & done", CWD, W),
    ("heavy-build taskset -c 0 cargo test", CWD, W),
    ("env FOO=1 nice -n 5 taskset -c 0 make", CWD, W),
    ("sh -c 'taskset -c 1 sleep 1'", CWD, W),
    ("bash -lc 'numactl --physcpubind=30,31 ./bench'", CWD, W),
    ("numactl -C 0-3 ./bench", CWD, W),
    ("numactl --physcpubind 4 ./bench", CWD, W),
    ("chrt -f 50 ./latency-test", CWD, W),
    ("chrt -r 10 ./latency-test", CWD, W),
    ("chrt --fifo 50 ./latency-test", CWD, W),
    ("chrt 50 ./latency-test", CWD, W),
    ("sudo chrt -f -p 50 1234", CWD, W),
    ("sh -c 'while :; do :; done' &", CWD, W),
    ("while true; do true; done", CWD, W),
    ("timeout 5 bash -c 'while :; do :; done'", CWD, W),
    ("taskset -c 0 sleep 1 # noqa: build-guard", CWD, OK),
    # --- CPU-related commands that are fine ---
    ("numactl --hardware", CWD, OK),
    ("numactl --interleave=all ./bench", CWD, OK),
    ("chrt -p 1234", CWD, OK),
    ("chrt -b 0 ./batch-job", CWD, OK),
    ("chrt -i 0 ./idle-job", CWD, OK),
    ("while :; do sleep 1; done", CWD, OK),
    ("while true; do date; sleep 5; done", CWD, OK),
    ("while read -r l; do echo $l; done < f", CWD, OK),
    ("rg taskset ~/src", CWD, OK),
    ('git commit -m "warn on taskset" -- a.sh', CWD, OK),
    # --- forced dotnet rebuilds: warned, wrapped or not ---
    ("heavy-build dotnet build X.csproj -c Debug --no-incremental", CWD, W),
    ("dotnet test X.csproj --no-incremental", CWD, W),
    ("heavy-build dotnet msbuild X.sln -t:Rebuild", CWD, W),
    ("heavy-build dotnet build X.sln '/t:Clean;Rebuild'", CWD, W),
    ("heavy-build dotnet build X.sln -target:Rebuild", CWD, W),
    ("heavy-build dotnet build X.sln -t:Build", CWD, OK),
    ("heavy-build dotnet build X.csproj --no-restore", CWD, OK),
    ('git commit -m "drop --no-incremental from dotnet build" -- a.sh', CWD, OK),
    ("rg -- --no-incremental tools/", CWD, OK),
    # --- monorepo Wine test runner: warned when not under heavy-build ---
    ("tools/wine/run-tests.sh --filter Foo Bar.Tests", MONO, W),
    ("./tools/wine/run-tests.sh Bar.Tests", MONO, W),
    ("bash tools/wine/run-tests.sh Bar.Tests", MONO, W),
    ("./run-tests.sh --filter Foo Bar.Tests", f"{MONO}/tools/wine", W),
    ("cd ~/work/desktop/master && tools/wine/run-tests.sh X", CWD, W),
    ("heavy-build tools/wine/run-tests.sh --filter Foo Bar.Tests", MONO, OK),
    ("HEAVY_BUILD_PRIORITY=low heavy-build ./tools/wine/run-tests.sh X", MONO, OK),
    ("./run-tests.sh", CWD, OK),
    ("sed -n 1,20p tools/wine/run-tests.sh", MONO, OK),
    # --- heavy-build in the foreground: no background warning ---
    ("heavy-build --help", CWD, OK),
    # --- dotnet-dump under Wine outside jobd: warned, not blocked (2026-11-10) ---
    ("wine ~/.dotnet/dotnet.exe ~/tools/dotnet-dump.dll collect -p 1234 -o /var/tmp/x.dmp", CWD, W),
    ("WINEPREFIX=/p wine dotnet.exe dotnet-dump collect --type Full -p 12", CWD, W),
    ("job submit --detach -- wine dotnet.exe dotnet-dump.dll collect -p 12", CWD, OK),
    ("job run --on home -- wine dotnet.exe dotnet-dump.dll collect -p 12", CWD, OK),
    ("heavy-build wine dotnet.exe dotnet-dump.dll collect -p 12", CWD, OK),
    ("SMOKE_DUMP_IN_JOB=1 wine dotnet.exe dotnet-dump.dll collect -p 12", CWD, OK),
    ("wine dotnet.exe dotnet-dump.dll collect -p 12 # noqa: build-guard", CWD, OK),
    ("dotnet-dump --help", CWD, OK),
    ('git commit -m "wine dotnet-dump note" -- a.md', CWD, OK),
    # --- bypass ---
    ("CARGO_BUILD_BUILD_DIR=/var/tmp/x cargo test # noqa: build-guard", CWD, OK),
    # --- unrelated ---
    ("ls -la", CWD, OK),
    ("git status", CWD, OK),
]


# Run with tool_input.run_in_background = true (shape checked on a real
# payload 2026-10-20: the key is present and true only for background calls).
bg_cases = [
    ("heavy-build cargo test -p mux", CWD, W),
    ("heavy-build dotnet build Foo.sln", CWD, W),
    ("HEAVY_BUILD_PRIORITY=low heavy-build tools/wine/run-tests.sh X", MONO, W),
    ("nohup heavy-build cargo build > log 2>&1", CWD, W),
    ("cd ~/src/frankenterm && heavy-build cargo build", CWD, W),
    ("cargo test", CWD, W),
    (
        "systemd-run --user --unit=hb-x --collect --same-dir heavy-build cargo test",
        CWD,
        OK,
    ),
    ("sleep 30; echo done", CWD, OK),
    ("tail -f ~/.local/state/heavy-build/live.log", CWD, OK),
    ("heavy-build cargo test # noqa: build-guard", CWD, OK),
]


def run(command, cwd, background=None):
    tool_input = {"command": command}
    if background is not None:
        tool_input["run_in_background"] = background
    payload = json.dumps(
        {
            "hook_event_name": "PreToolUse",
            "tool_name": "Bash",
            "cwd": cwd,
            "tool_input": tool_input,
        }
    )
    return subprocess.run(["bash", HOOK], input=payload, capture_output=True, text=True)


def outcome(result):
    if result.returncode == 2:
        return B
    if result.returncode == 0 and "additionalContext" in result.stdout:
        return W
    if result.returncode == 0:
        return OK
    return f"rc={result.returncode}"


def main():
    syntax = subprocess.run(["bash", "-n", HOOK], capture_output=True, text=True)
    if syntax.returncode != 0:
        print("FAIL hook is not valid bash:", syntax.stderr.strip())
        sys.exit(1)

    fails = 0
    for command, cwd, expected in cases:
        result = run(command, cwd)
        got = outcome(result)
        if got != expected:
            fails += 1
            print(f"FAIL got={got} want={expected}  {command!r} (cwd={cwd})")
            if result.stderr.strip():
                print("   stderr:", result.stderr.strip()[:300])

    for command, cwd, expected in bg_cases:
        got = outcome(run(command, cwd, background=True))
        if got != expected:
            fails += 1
            print(f"FAIL background got={got} want={expected}  {command!r}")

    # run_in_background false or a non-boolean value: no background warning.
    for value in (False, "true", 1):
        got = outcome(run("heavy-build cargo test", CWD, background=value))
        if got != OK:
            fails += 1
            print(f"FAIL run_in_background={value!r} got={got} want={OK}")

    # The warnings name the right advice.
    checks = (
        (
            ("heavy-build cargo test", CWD, True),
            ("background shell", "job submit --detach"),
        ),
        (
            ("dotnet build X.csproj --no-incremental", CWD, None),
            ("full rebuild", "heavy-build <command>"),
        ),
        (
            ("tools/wine/run-tests.sh X", MONO, None),
            ("tools/wine/run-tests.sh", "heavy-build <command>"),
        ),
    )
    for (command, cwd, background), wants in checks:
        text = run(command, cwd, background).stdout
        for want in wants:
            if want not in text:
                fails += 1
                print(f"FAIL warning for {command!r} lacks {want!r}")
    # The no_wrapper warning no longer suggests a background shell.
    if "in the background if" in run("cargo test", CWD).stdout:
        fails += 1
        print("FAIL no_wrapper warning still suggests a background shell")

    # A garbage payload must fail open.
    bad = subprocess.run(
        ["bash", HOOK], input="not json", capture_output=True, text=True
    )
    if bad.returncode != 0 or bad.stdout.strip():
        fails += 1
        print(f"FAIL garbage payload rc={bad.returncode}")

    # A detector that crashes after printing a block line must fail open.
    with tempfile.TemporaryDirectory(dir="/var/tmp/claude") as tmp:
        shutil.copy(HOOK, tmp)
        Path(tmp, "build-detect.py").write_text(
            "import sys\nprint('block\\tbuild_dir\\tx')\nsys.exit(1)\n"
        )
        broken = subprocess.run(
            ["bash", str(Path(tmp, "build-guard.sh"))],
            input=json.dumps({"cwd": CWD, "tool_input": {"command": "cargo test"}}),
            capture_output=True,
            text=True,
        )
    if broken.returncode != 0:
        fails += 1
        print(f"FAIL broken detector rc={broken.returncode}")

    # The dotnet warning names the compiler server; the cargo warning does not.
    server = "Roslyn compiler server"
    for command, want in (
        ("dotnet run", True),
        ("dotnet test", True),
        ("cargo test", False),
    ):
        text = run(command, CWD).stdout
        if (server in text) != want:
            fails += 1
            print(f"FAIL compiler server note for {command!r}: want={want}")

    # The pin warning names the incident and keeps the build warning.
    text = run("cargo test; taskset -c 30 sleep 1", CWD).stdout
    for want in (
        "2026-10-13",
        "CPUs 30 and 31",
        "heavy-build <command>",
        "noqa: build-guard",
    ):
        if want not in text:
            fails += 1
            print(f"FAIL pin warning lacks {want!r}")

    # The block message names the queue commands.
    err = run("systemd-run --user --unit=x wine foo.exe", CWD).stderr
    for want in ("job submit --class app-run", "heavy-build --class app-run", "noqa: build-guard"):
        if want not in err:
            fails += 1
            print(f"FAIL bare systemd-run message lacks {want!r}")
    if "systemd-run --user --unit=<name>" in err:
        fails += 1
        print("FAIL bare systemd-run message still shows a systemd-run form")
    shutil.rmtree(FIX, ignore_errors=True)

    total = len(cases) + len(bg_cases) + 3 + 6 + 1 + 2 + 3 + 4 + 4
    print(f"{total - fails}/{total} correct")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
