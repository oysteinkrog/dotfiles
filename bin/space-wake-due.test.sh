#!/usr/bin/env bash
# Tests for space-wake-due: --due, a list that cannot be read is an error.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/space-wake-due.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/space-wake
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/space-wake-due-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

F=$T/home/.config/herdr-app/mods/space-freeze; mkdir -p "$F"

echo 'exit 1' > "$F/freeze.sh"; run bash "$SCRIPT" --due
is "the list cannot be read: error" "$RC" 1
echo 'echo not-json' > "$F/freeze.sh"; run bash "$SCRIPT" --due
is "the list makes no sense: error" "$RC" 1
echo 'echo "[]"' > "$F/freeze.sh"; run bash "$SCRIPT" --due
is "no frozen spaces: 0" "$RC" 0
echo 'echo "[{\"space\":\"sp1\",\"wake_at\":99999999999}]"' > "$F/freeze.sh"; run bash "$SCRIPT" --due
is "a wakeup that is not due yet: 0" "$RC" 0

# systemd-run is a stand-in, so nothing is started.
fake systemd-run 'exit ${LAUNCH_RC:-0}'
DUE=$T/home/.local/state/space-wake/sp0000001.due
echo 'echo "[{\"space\":\"sp0000001\",\"wake_at\":5}]"' > "$F/freeze.sh"
run env LAUNCH_RC=1 bash "$SCRIPT" --due
is "a wake that does not start: error, and tried again" "$RC $(cat "$DUE" 2>/dev/null)" "1 "
run bash "$SCRIPT" --due
is "a wake that starts: 0, and marked" "$RC $(cat "$DUE" 2>/dev/null)" "0 5"

echo 'exit 0' > "$F/freeze.sh"; run bash "$SCRIPT" --due
is "the list is an empty answer: error" "$RC" 1
rm "$DUE"; mkdir "$DUE"; echo 'echo "[{\"space\":\"sp0000001\",\"wake_at\":5}]"' > "$F/freeze.sh"
run bash "$SCRIPT" --due
is "the wake cannot be marked: error" "$RC" 1

exit $fail
