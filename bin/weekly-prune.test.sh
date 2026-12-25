#!/usr/bin/env bash
# Tests for weekly-prune: a failed item reaches the exit code.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/weekly-prune.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/weekly-prune
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/weekly-prune-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

# Only the uv item runs, with a stand-in for uv, so nothing real is cleaned.
fake uv '[ "$2" = dir ] && { echo "$T/cache"; exit 0; }
echo "$* timeout=${UV_LOCK_TIMEOUT:-}" >> "$T/uv-calls"; [ -z "${UV_MSG:-}" ] || echo "$UV_MSG" >&2
[ "${UV_RC:-0}" != 0 ] || rm -f "$T/cache/old"; exit ${UV_RC:-0}'
mkdir "$T/cache"; : > "$T/cache/.lock"
p() { run env WEEKLY_PRUNE_HOME="$T/home" WEEKLY_PRUNE_STATE="$T/state" "$@" python3 "$SCRIPT" --only uv --apply; }

out() { cat "$T/out"; : > "$T/out"; }
p UV_RC=2 UV_MSG="error: cache is broken"; is "uv failed for another reason: error" "$RC $(out | grep -c 'rc=2: error: cache is broken')" "1 1"
truncate -s 1G "$T/cache/old"
p UV_RC=0; is "uv worked: 0, and it says what was freed" "$RC $(out | grep -c '^uv *1.00 GiB  uv cache prune rc=0')" "0 1"
is "it waits 30 seconds for the lock, and never uses --force" "$(sort -u "$T/uv-calls")" "cache prune timeout=30"

# Another program holds the lock. Its arguments must not reach the log.
BUSY="error: Timeout (30s) when waiting for lock on \`$T/cache\` at \`.lock\`, is another uv process running?"
flock "$T/cache/.lock" sh -c 'sleep 60; :' PRIVATE-VALUE & HOLD=$!
until ! flock -n "$T/cache/.lock" true; do sleep 0.1; done
p UV_RC=2 UV_MSG="$BUSY"; out > "$T/line"
is "lock taken: skipped, 0" "$RC $(grep -c 'uv skipped, cache in use by flock > sh; cache is 0.00 GiB' "$T/line")" "0 1"
is "no arguments in the output or the log" "$(cat "$T/line" "$T/state/log" | grep -c PRIVATE)" 0
truncate -s 51G "$T/cache/big"; p UV_RC=2 UV_MSG="$BUSY"; out > "$T/line"
is "lock taken and the cache over 50 GiB: error" "$RC $(grep -c 'uv skipped' "$T/line") $(grep -c 'uv cache is 51.00 GiB, over the limit' "$T/line")" "1 1 1"
p UV_RC=0; is "cleaned, but still over 50 GiB: error" "$RC" 1; out > /dev/null
rm "$T/cache/big"; pkill -P "$HOLD"; wait "$HOLD" 2>/dev/null

# Neither the programs nor the size can be found out: it says so, and that is no failure.
fake du 'exit 1'
p UV_RC=2 UV_MSG="$BUSY"
is "nothing can be found out: skipped, 0, and it says so" "$RC $(out | grep -c 'in use by programs that could not be found out; cache is of unknown size')" "0 1"

# An unknown size is an error in the third run in a row. A du that ends with an error gives no size.
fake du 'echo "4096 x"; exit 1'
p UV_RC=0; is "du fails after it printed a number: unknown, the second time: 0" "$RC $(out | grep -c 'unknown size')" "0 1"
run env WEEKLY_PRUNE_HOME="$T/home" WEEKLY_PRUNE_STATE="$T/state" python3 "$SCRIPT" --only uv; out > /dev/null
is "a dry run does not count" "$RC $(cat "$T/state/uv-size-unknown")" "0 2"
p UV_RC=0; is "the third time in a row: error" "$RC $(out | grep -c '3 runs in a row')" "1 1"
rm "$T/bin/du"; p UV_RC=0; is "a known size clears the count" "$RC $(ls "$T/state/uv-size-unknown" 2>/dev/null)" "0 "

exit $fail
