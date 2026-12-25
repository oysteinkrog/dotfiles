#!/usr/bin/env python3
"""Tests for wine-prefix-guard.sh. Run: python3 wine-prefix-guard.test.py <monorepo checkout>

The checkout must have tools/wine/prefix-check.sh. HOME is a temporary folder, so the prefixes
here are fakes made of files.
"""

import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = Path(sys.argv[1]).resolve()

GOOD_REG = """WINE REGISTRY Version 2
[Software\\\\Microsoft\\\\Avalon.Graphics] 1
"DisableHWAcceleration"=dword:00000000

[Software\\\\Wine\\\\DllOverrides] 1
"d3d11"="native"
"d3d9"="native"
"dxgi"="native"
"windows.storage.applicationdata"=""
"""


def make_prefix(path: Path, good: bool, dotnet: str | None = None) -> None:
    path.mkdir(parents=True)
    (path / "system.reg").write_text("WINE REGISTRY Version 2\n")
    (path / "user.reg").write_text(GOOD_REG if good else "WINE REGISTRY Version 2\n")
    if not good:
        return
    (path / "dxvk.conf").write_text(
        "dxgi.hideNvidiaGpu = False\nd3d9.deferSurfaceCreation = True\n"
    )
    s32 = path / "drive_c/windows/system32"
    s32.mkdir(parents=True)
    for dll in ("d3d9", "d3d11", "dxgi"):
        (s32 / f"{dll}.dll").write_bytes(b"MZ dxvk")
    version = dotnet or (
        (REPO / "tools/wine/prefix-check.sh")
        .read_text()
        .split("MC_DOTNET_VERSION=")[1]
        .split()[0]
    )
    shared = path / "drive_c/Program Files/dotnet/shared"
    (shared / "Microsoft.WindowsDesktop.App" / version).mkdir(parents=True)
    (
        shared / "Microsoft.WindowsDesktop.App" / version / "PresentationFramework.dll"
    ).write_bytes(b"MZ")
    (shared / "Microsoft.NETCore.App" / version).mkdir(parents=True)
    (
        shared / "Microsoft.NETCore.App" / version / "System.Private.CoreLib.dll"
    ).write_bytes(b"MZ")


def run(home: Path, command: str) -> bool:
    """True when the hook denies the command."""
    env = {k: v for k, v in os.environ.items() if k != "WINEPREFIX"}
    env["HOME"] = str(home)
    payload = json.dumps({"tool_input": {"command": command}, "cwd": str(REPO)})
    out = subprocess.run(
        ["bash", str(HERE / "wine-prefix-guard.sh")],
        input=payload,
        capture_output=True,
        text=True,
        env=env,
        check=True,
    ).stdout
    return (
        bool(out.strip())
        and json.loads(out)["hookSpecificOutput"]["permissionDecision"] == "deny"
    )


def main() -> int:
    with tempfile.TemporaryDirectory(dir="/var/tmp") as tmp:
        home = Path(tmp)
        base = home / ".local/share/wineprefixes"
        make_prefix(base / "motioncatalyst", good=True)
        make_prefix(base / "motioncatalyst-ui-bare", good=False)
        make_prefix(base / "motioncatalyst-ui-oldnet", good=True, dotnet="10.0.12")
        cases = [
            # (command, denied)
            ("ls -la", False),
            ("echo wine is fine", False),
            (f"WINEPREFIX={base}/motioncatalyst wine reg query HKCU", False),
            (f"WINEPREFIX={base}/motioncatalyst-ui-bare wine MotionCatalyst.exe", True),
            (
                "WINEPREFIX=~/.local/share/wineprefixes/motioncatalyst-ui-bare wineboot -u",
                True,
            ),
            (
                "WINEPREFIX=$HOME/.local/share/wineprefixes/motioncatalyst-new wineboot",
                True,
            ),
            (
                f"export WINEPREFIX={base}/motioncatalyst-ui-bare; cd /x && wine cmd /c ver",
                True,
            ),
            (
                f"env WINEPREFIX={base}/motioncatalyst-ui-bare nice -n 10 wine foo.exe",
                True,
            ),
            (
                f"timeout 60 env WINEPREFIX={base}/motioncatalyst-ui-bare winetricks dxvk",
                True,
            ),
            ("wine BUILD/x64_Debug/MotionCatalyst.exe", True),
            # Found by reading, 2026-12-25: text about a Wine call was read as the call.
            ("cat > note.md <<'EOF'\nwine MotionCatalyst.exe\nEOF", False),
            ("cat > note.txt <<'EOF'\nwine MotionCatalyst.exe\nEOF", False),
            # Only .md and .txt are notes: the text of any other file can run later.
            ("cat > a.sh <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ("cat > a.py <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ("cat > ~/.bashrc <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ("cat > /etc/cron.d/x <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ("cat > a.MD <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ("cat > 'a.md'.sh <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ('git commit -m "docs: a; wine MotionCatalyst.exe; b" -- a.md', False),
            ("git commit -F - <<'EOF'\nfix: start\n\nwine MotionCatalyst.exe\nEOF", False),
            ("cat <<'EOF'\nx\nEOF\nwine MotionCatalyst.exe", True),
            # Text that a shell runs is not just text.
            ("bash <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ("bash -c 'a; wine MotionCatalyst.exe x; b'", True),
            ("echo 'a; wine MotionCatalyst.exe x; b' | bash", True),
            ("bash -c 'wine MotionCatalyst.exe x'", True),
            ("eval 'wine MotionCatalyst.exe x'", True),
            # A # inside a word is no comment.
            (f"env X=fix#12 WINEPREFIX={base}/motioncatalyst-ui-bare wine foo.exe", True),
            ("wine MotionCatalyst.exe x#'a; b'", True),
            # What looks like a heredoc hides nothing.
            ("# see <<EOF\nwine MotionCatalyst.exe", True),
            ("ls # see <<EOF\nwine MotionCatalyst.exe", True),
            ("echo $((1<<X))\nwine MotionCatalyst.exe", True),
            ("cat <<< EOF\nwine MotionCatalyst.exe", True),
            ("echo '<<EOF'\nwine MotionCatalyst.exe", True),
            ("cat <<'END-1'\nx\nEND-1\nwine MotionCatalyst.exe", True),
            ("cat <<'E F'\nx\nE F\nwine MotionCatalyst.exe", True),
            # Text that the shell runs.
            ('echo "$(ls; wine MotionCatalyst.exe x; ls)"', True),
            ('echo "`wine MotionCatalyst.exe`"', True),
            ("cat <<EOF\n$(wine MotionCatalyst.exe)\nEOF", True),
            ("cat > note.md <<'EOF'\n$(wine MotionCatalyst.exe)\nEOF", True),
            ("echo $'\\''; wine MotionCatalyst.exe; echo '", True),
            ("source /dev/stdin <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            (". /dev/stdin <<'EOF'\nwine MotionCatalyst.exe\nEOF", True),
            ("cat > n <<'EOF'\nwine MotionCatalyst.exe\nEOF\nbash n", True),
            # Too long to look at in parts: the whole text.
            ('git commit -m "a; wine MotionCatalyst.exe; b"\n' + "ls\n" * 7000, True),
            # An export in a nested shell does not reach the next command.
            (
                f"bash -c 'export WINEPREFIX={base}/motioncatalyst'; wine MotionCatalyst.exe",
                True,
            ),
            ("WINEPREFIX=/var/tmp/other wine notepad", False),
            ("wine notepad", False),
            (f"WINEPREFIX={base}/motioncatalyst-ui-oldnet wine MotionCatalyst.exe", False),
            (
                f"WINEPREFIX={base}/motioncatalyst-ui-bare wine x # noqa: wine-prefix",
                False,
            ),
            ("WINEPREFIX=$P/motioncatalyst-x wine foo", False),
            (f"WINEPREFIX={base}/motioncatalyst-ui-bare wineserver -k", False),
            (f"WINEPREFIX={base}/motioncatalyst-ui-bare tools/wine/run-mc.sh", False),
        ]
        failed = 0
        for command, want in cases:
            got = run(home, command)
            if got != want:
                failed += 1
                print(f"FAIL want deny={want} got {got}: {command}")
        # Slow in an earlier draft. The hook must answer long before Claude Code gives up on it.
        slow = [
            ("500 bash -c", "bash -c 'ls'\n" * 500),
            ("3,000 bash -c", "bash -c 'ls'\n" * 3000),
            ("5,000 open braces", "${" * 5000),
            ("3,900 times eval", "eval " * 3900),
            ("100 calls in a good prefix", f"WINEPREFIX={base}/motioncatalyst wine x\n" * 100),
        ]
        for name, command in slow:
            start = time.monotonic()
            denied = run(home, f"{command}\nwine MotionCatalyst.exe")
            took = time.monotonic() - start
            print(f"{name}: {took:.2f} s")
            if took > 2 or not denied:
                failed += 1
                print(f"FAIL {name}: {took:.2f} s, deny={denied}")
        total = len(cases) + len(slow)
        print(f"{total - failed}/{total} passed")
        return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
