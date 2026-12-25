#!/usr/bin/env bash
# Tests for aiolos-room-wake: a guard without a reading for 30 minutes is an error.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/aiolos-room-wake.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/aiolos-room-wake
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/aiolos-room-wake-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

fake with-secrets '[ -z "${ROOM:-}" ] || echo "{\"capacity\":{\"now_avail\":$ROOM}}"; exit ${POLL_RC:-0}'
w() { run env AIOLOS_ROOM_WAKE_GAP=0 "$@" bash "$SCRIPT"; }

for _ in 1 2 3 4 5; do w ROOM=; done
is "five misses are still normal" "$RC" 0
w ROOM=; is "the sixth miss is an error" "$RC" 1
w ROOM=9; is "a reading ends well" "$RC" 0
w ROOM=; is "and the count starts again" "$RC" 0

# Room is low: the wake itself must work, or the run is an error and no cooldown starts.
FIRED=$T/home/.local/state/aiolos-room-wake/last-fire
P=$T/home/.local/state/claude-persist/sessions F=$T/home/.config/herdr-app/mods/space-freeze
fake hc 'case $1 in get) echo "{\"status\":\"${ST:-}\",\"labels\":{\"herdr.space\":\"sp1\"}}";; send) exit ${SEND_RC:-0};; esac'
fake space-wake 'exit ${WAKE_RC:-0}'
w ROOM=1; is "low, no session by that name: error" "$RC" 1
mkdir -p "$P" "$F"; echo '{"hc":{"name":"manager-tokens","space":"sp1","terminal":"t1"}}' > "$P/x.json"
echo 'echo "[]"' > "$F/freeze.sh"
w ROOM=1 ST=; is "low, hc gives no status: error" "$RC" 1
w ROOM=1 ST=idle SEND_RC=1; is "low, the prompt could not be sent: error" "$RC" 1
w ROOM=1 ST=working; is "low, the session is busy: 0" "$RC" 0
echo 'echo "[{\"space\":\"sp1\"}]"' > "$F/freeze.sh"
w ROOM=1 WAKE_RC=1; is "low, space-wake fails: error, no cooldown" "$RC $(ls "$FIRED" 2>/dev/null)" "1 "
w ROOM=1; is "low, space-wake works: 0, cooldown starts" "$RC $(ls "$FIRED" 2>/dev/null)" "0 $FIRED"

rm "$FIRED"
w ROOM=1 ST=idle; is "low, the space is on the list: not typed into a terminal" "$RC $(ls "$FIRED" 2>/dev/null)" "0 $FIRED"

# What was sent to a terminal, and what was woken.
fake hc 'case $1 in get) echo "{\"status\":\"idle\",\"labels\":{\"herdr.space\":\"${LABEL-sp1}\"}}";; send) echo sent >> "$T/did";; esac'
fake space-wake 'echo woke >> "$T/did"'
did() { cat "$T/did" 2>/dev/null; rm -f "$T/did" "$FIRED"; }
did > /dev/null
echo 'exit 1' > "$F/freeze.sh"; w ROOM=1; is "low, the frozen list fails: error, nothing sent" "$RC $(did)" "1 "
echo 'exit 0' > "$F/freeze.sh"; w ROOM=1; is "low, the frozen list is empty: error, nothing sent" "$RC $(did)" "1 "
echo 'echo oops' > "$F/freeze.sh"; w ROOM=1; is "low, the frozen list is not JSON: error, nothing sent" "$RC $(did)" "1 "
echo 'echo "[5]"' > "$F/freeze.sh"; w ROOM=1; is "low, jq cannot search the frozen list: error, nothing sent" "$RC $(did)" "1 "
echo 'echo "[{\"space\":\"sp12\"}]"' > "$F/freeze.sh"; w ROOM=1; is "low, only sp12 is frozen: sp1 is running, so it is told" "$RC $(did)" "0 sent"

w ROOM=1 LABEL=sp2; is "low, the terminal belongs to another space now: error, nothing sent" "$RC $(did)" "1 "
w ROOM=1 LABEL=; is "low, the terminal has no space label: error, nothing sent" "$RC $(did)" "1 "
w ROOM=0.00001; is "almost no room (1e-05 in JSON) is a reading" "$RC $(did)" "0 sent"

# Readings and MIN are values, never program text for awk.
M=$T/home/.local/state/aiolos-room-wake/misses; rm -f "$M"
w ROOM="\"9+0*system(\\\"touch $T/ran\\\")\""; is "a reading that is no number: a miss, and not run" "$RC $(cat "$M") $(ls "$T/ran" 2>/dev/null)" "0 1 "
rm -f "$M"; w ROOM=9 POLL_RC=28; is "a poll that ends with an error is a miss, whatever it printed" "$RC $(cat "$M")" "0 1"
mkdir -p "$T/home/.config"; echo 'AIOLOS_ROOM_WAKE_MIN=four' > "$T/home/.config/aiolos-room-wake.conf"
w ROOM=9; is "MIN in the settings file is no number: error" "$RC" 1; rm "$T/home/.config/aiolos-room-wake.conf"
did > /dev/null

# A state file that cannot be written: here a folder stands in its place.
mkdir "$FIRED"; w ROOM=1; is "the cooldown cannot be saved: error" "$RC" 1; rmdir "$FIRED"
M=$T/home/.local/state/aiolos-room-wake/misses
mkdir "$M"; w ROOM=; is "the count of misses cannot be saved: error" "$RC" 1
rm -f "$T/did"; w ROOM=1; is "the count cannot be reset: error, but it still wakes" "$RC $(did)" "1 sent"; rmdir "$M"

exit $fail
