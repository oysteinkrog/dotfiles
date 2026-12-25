#!/usr/bin/env bash
# Tests for managers-lane-sync: a lane that stays behind, or is gone, becomes an error.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/managers-lane-sync.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/managers-lane-sync
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/managers-lane-sync-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

W=$T/home/work/desktop/managers
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null
commit() { echo "$1" > "$T/src/f"; git -C "$T/src" add f; GIT_COMMITTER_DATE="$1T12:00:00Z" git -C "$T/src" commit -qm "$1" --date "$1T12:00:00Z"; }
git init -q -b master "$T/src"; commit 2026-11-11
mkdir -p "$T/home/work/desktop"; git clone -q -o if "$T/src" "$W"
commit 2026-12-25
echo edit > "$W/f"

SINCE=$T/home/.local/state/managers-lane-sync/behind-since
ago() { mkdir -p "${SINCE%/*}"; echo $(( $(date +%s) - $1 * 3600 )) > "$SINCE"; }   # first seen behind H hours ago
nogit() { printf '#!/bin/sh\ncase "$1" in %s) exit 128;; esac\nexec /usr/bin/git "$@"\n' "$1" > "$T/bin/git"; chmod +x "$T/bin/git"; }

run bash "$SCRIPT"
is "changes, first seen behind now: a normal skip, whatever the commit dates" "$RC" 0
is "the time is kept" "$(grep -cE '^[0-9]+$' "$SINCE")" 1
ago 23; run bash "$SCRIPT"; is "behind for 23 hours: a normal skip" "$RC" 0
ago 25; run bash "$SCRIPT"; is "behind for 25 hours: error" "$RC" 1
# The time file and the lock.
for t in "" abc $(( $(date +%s) + 7200 )); do
  echo "$t" > "$SINCE"; run bash "$SCRIPT"
  is "the time file holds '${t:0:3}' (nothing, no number, the future): error, kept" "$RC $(cat "$SINCE")" "1 $t"
done
ago 1; chmod 200 "$SINCE"; run bash "$SCRIPT"; chmod 600 "$SINCE"
is "the time file cannot be read: error" "$RC" 1
LOCK=${SINCE%/*}/lock; rm -f "$LOCK"; ago 1; run bash "$SCRIPT"
is "the lock file holds the start time of the run" "$(grep -cE '^[0-9]+$' "$LOCK")" 1
flock "$LOCK" sleep 30 & HOLD=$!
until ! flock -n "$LOCK" true; do sleep 0.1; done
echo $(( $(date +%s) - 7300 )) > "$LOCK"; run bash "$SCRIPT"; run bash "$SCRIPT"
is "another run is going for over 2 hours: error, also the second time" "$RC $(grep -c 'going for 121 minutes' "$T/out")" "1 2"
: > "$LOCK"; run bash "$SCRIPT"; is "another run is going, no start time: error" "$RC" 1
date +%s > "$LOCK"; rm "$SINCE"; run bash "$SCRIPT"
is "another run is going: 0, says so, does nothing" "$RC $(tail -1 "$T/out") $(ls "$SINCE" 2>/dev/null)" "0 another run is going, nothing done "
pkill -P "$HOLD"; wait "$HOLD" 2>/dev/null
git -C "$W" checkout -q -- f
nogit status; run bash "$SCRIPT"
is "git status fails: error, and it does not move" "$RC $(/usr/bin/git -C "$W" log -1 --format=%s)" "1 2026-11-11"
ago 1; nogit rev-list; run bash "$SCRIPT"; is "git rev-list fails: error" "$RC" 1
rm "$T/bin/git"; run bash "$SCRIPT"
is "a clean lane moves" "$RC $(git -C "$W" log -1 --format=%s)" "0 2026-12-25"
is "and the time is cleared" "$(ls "$SINCE" 2>/dev/null)" ""
echo edit > "$W/f"; ago 25; run bash "$SCRIPT"
is "changes, but nothing new: 0, and the time is cleared" "$RC $(ls "$SINCE" 2>/dev/null)" "0 "
git -C "$W" checkout -q -- f
# Somebody's ignored file stands where a new commit puts a file.
echo local >> "$W/.git/info/exclude"; echo mine > "$W/local"
echo repo > "$T/src/local"; git -C "$T/src" add local; commit 2026-12-26
rm -f "$SINCE"; run bash "$SCRIPT"
is "an ignored file in the way: error, not overwritten, not moved" "$RC $(cat "$W/local") $(git -C "$W" log -1 --format=%s)" "1 mine 2026-12-25"
rm "$W/local"
git -C "$W" checkout -q --orphan own; git -C "$W" commit -qm own; run bash "$SCRIPT"
is "commits with no common history: skipped, it does not move" "$RC $(git -C "$W" log -1 --format=%s)" "0 own"
rm -f "$SINCE"; mkdir "$SINCE"; run bash "$SCRIPT"
is "the time cannot be written: error" "$RC" 1
mv "$W" "$W.gone"; run bash "$SCRIPT"
is "a missing lane: error" "$RC" 1

exit $fail
