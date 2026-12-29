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

# Room is low: a run must start, or the check is an error and no cooldown starts.
FIRED=$T/home/.local/state/aiolos-room-wake/last-fire
fake agent-run 'echo "$*" >> "$T/did"; exit ${RUN_RC:-0}'
did() { cat "$T/did" 2>/dev/null; rm -f "$T/did"; }
w ROOM=1 RUN_RC=1; is "low, agent-run fails: error, no cooldown" "$RC $(did) $(ls "$FIRED" 2>/dev/null)" "1 manager-tokens --why aiolos room 1 is under 4.0 "
w ROOM=1; is "low: one run starts, cooldown starts" "$RC $(did) $(ls "$FIRED" 2>/dev/null)" "0 manager-tokens --why aiolos room 1 is under 4.0 $FIRED"
w ROOM=1; is "low again within the hour: no second run" "$RC $(did)" "0 "
echo 0 > "$FIRED"; w ROOM=1; is "low again after the hour: a run starts" "$RC $(did)" "0 manager-tokens --why aiolos room 1 is under 4.0"
rm -f "$FIRED"; w ROOM=4; is "room at the limit: no run" "$RC $(did)" "0 "
run env AIOLOS_ROOM_WAKE_GAP=0 ROOM=1 bash "$SCRIPT" --dry-run; is "a dry run starts nothing" "$RC $(did) $(ls "$FIRED" 2>/dev/null)" "0  "
w ROOM=0.00001; is "almost no room (1e-05 in JSON) is a reading" "$RC $(did)" "0 manager-tokens --why aiolos room 0 is under 4.0"
rm -f "$FIRED"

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
rm -f "$T/did" "$FIRED"; w ROOM=1; is "the count cannot be reset: error, but a run still starts" "$RC $(did)" "1 manager-tokens --why aiolos room 1 is under 4.0"; rmdir "$M"

exit $fail
