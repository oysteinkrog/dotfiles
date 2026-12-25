#!/usr/bin/env bash
# Tests for desktop-master-sync: a checkout that stays behind becomes an error.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/desktop-master-sync.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/desktop-master-sync
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/desktop-master-sync-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

W=$T/home/work/desktop/master
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null
commit() { echo "$1" > "$T/src/f"; git -C "$T/src" add f; GIT_COMMITTER_DATE="$1T12:00:00Z" git -C "$T/src" commit -qm "$1" --date "$1T12:00:00Z"; }
git init -q -b master "$T/src"; commit 2026-11-11
mkdir -p "$T/home/work/desktop"; git clone -q -o if "$T/src" "$W"
git -C "$W" checkout -q --detach; commit 2026-12-25
: > "$W/.git/index.lock"

SINCE=$T/home/.local/state/desktop-master-sync/behind-since
ago() { mkdir -p "${SINCE%/*}"; echo $(( $(date +%s) - $1 * 3600 )) > "$SINCE"; }   # first seen behind H hours ago
echo theirs > "$W/.git/FETCH_HEAD"

run bash "$SCRIPT"
is "a lock, first seen behind now: a normal skip, whatever the commit dates" "$RC" 0
is "the time is kept" "$(grep -cE '^[0-9]+$' "$SINCE")" 1
is "FETCH_HEAD of the checkout is not touched" "$(cat "$W/.git/FETCH_HEAD")" theirs
ago 47; run bash "$SCRIPT"; is "behind for 47 hours: a normal skip" "$RC" 0
ago 49; run bash "$SCRIPT"; is "behind for 49 hours: error" "$RC" 1
is "it says how long" "$(grep -c 'behind for 49 hours' "$T/out")" 1
rm "$W/.git/index.lock"

echo edit > "$W/f"; run bash "$SCRIPT"
is "local edits, behind for 49 hours: error, and the edit is still there" "$RC $(cat "$W/f")" "1 edit"
# Three versions of f: HEAD has 2026-11-11, staged is "staged", the file is what if/master has.
echo staged > "$W/f"; git -C "$W" add f; echo 2026-12-25 > "$W/f"; ago 1; run bash "$SCRIPT"
is "a staged version of its own: skipped, not lost" "$RC $(git -C "$W" show :f) $(git -C "$W" log -1 --format=%s)" "0 staged 2026-11-11"
git -C "$W" reset -q --hard
# A file, or a staged file, that already equals if/master is somebody's work too.
echo 2026-12-25 > "$W/f"; run bash "$SCRIPT"
is "a file that equals if/master: skipped, left as it is" "$RC $(cat "$W/f") $(git -C "$W" log -1 --format=%s)" "0 2026-12-25 2026-11-11"
git -C "$W" add f; echo 2026-11-11 > "$W/f"; run bash "$SCRIPT"
is "staged, and the file equals HEAD: skipped, still staged" "$RC $(git -C "$W" show :f) $(git -C "$W" log -1 --format=%s)" "0 2026-12-25 2026-11-11"
git -C "$W" reset -q --hard
is "the script has no command that overwrites changes" "$(grep -vE '^ *#' "$SCRIPT" | grep -cE 'restore|reset|--force|checkout.* -f|stash|clean')" 0

echo edit > "$W/f"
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

# A git that fails when asked for the changed files must not read as "nothing changed".
printf '#!/bin/sh\ncase " $* " in *" diff --name-only HEAD "*) exit 128;; esac\nexec /usr/bin/git "$@"\n' > "$T/bin/git"; chmod +x "$T/bin/git"
run bash "$SCRIPT"; is "git diff fails: error, and it does not move" "$RC $(git -C "$W" log -1 --format=%s)" "1 2026-11-11"
rm "$T/bin/git"

run bash "$SCRIPT"
is "nothing in the way: it moves" "$RC $(git -C "$W" log -1 --format=%s)" "0 2026-12-25"
is "and the time is cleared" "$(ls "$SINCE" 2>/dev/null)" ""
is "FETCH_HEAD is still not touched" "$(cat "$W/.git/FETCH_HEAD")" theirs
echo edit > "$W/f"; : > "$W/.git/index.lock"; ago 49; run bash "$SCRIPT"
is "a lock, but nothing new: 0, and the time is cleared" "$RC $(ls "$SINCE" 2>/dev/null)" "0 "
rm "$W/.git/index.lock"; git -C "$W" checkout -q -- f

# A build in the checkout stops the run before the fetch. If that goes on for days, nobody looks.
(cd "$W" && exec sleep 60) & BUILD=$!
fake pgrep "case \"\$*\" in -x*) echo $BUILD;; esac"
run bash "$SCRIPT"; is "a build in the checkout: a normal skip" "$RC" 0
ago 49; run bash "$SCRIPT"; is "never able to look for 49 hours: error" "$RC" 1
kill "$BUILD"; rm "$T/bin/pgrep"

# Somebody's ignored file stands where a new commit puts a file.
echo local >> "$W/.git/info/exclude"; echo mine > "$W/local"
echo repo > "$T/src/local"; git -C "$T/src" add local; commit 2026-12-26
rm -f "$SINCE"; run bash "$SCRIPT"
is "an ignored file in the way: error, not overwritten, not moved" "$RC $(cat "$W/local") $(git -C "$W" log -1 --format=%s)" "1 mine 2026-12-25"
rm "$W/local"
# Somebody commits in the checkout between the comparison and the checkout.
printf '#!/bin/sh\ncase " $* " in *" rev-list --count "*) /usr/bin/git -C %s commit -q --allow-empty -m theirs;; esac\nexec /usr/bin/git "$@"\n' "$W" > "$T/bin/git"; chmod +x "$T/bin/git"
run bash "$SCRIPT"; rm "$T/bin/git"
is "HEAD moves during the run: skipped, their commit stays" "$RC $(git -C "$W" log -1 --format=%s)" "0 theirs"

git -C "$W" checkout -q --orphan own; git -C "$W" commit -qm own; git -C "$W" checkout -q --detach
rm -f "$SINCE"; run bash "$SCRIPT"
is "commits with no common history: skipped, it does not move" "$RC $(git -C "$W" log -1 --format=%s)" "0 own"
rm -f "$SINCE"; mkdir "$SINCE"; run bash "$SCRIPT"
is "the time cannot be written: error" "$RC" 1

exit $fail
