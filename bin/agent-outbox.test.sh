#!/usr/bin/env bash
# Tests for agent-outbox: a host that does not answer for 30 minutes is an error.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/agent-outbox.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/agent-outbox
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/agent-outbox-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

fake ssh 'exit ${SSH_RC:-0}'
D=$T/home/.local/share/agents/outbox-pull.down

run env SSH_RC=255 bash "$SCRIPT" pull castor
is "the first miss is normal" "$RC" 0
echo $(( $(date +%s) - 2400 )) > "$D"
run env SSH_RC=255 bash "$SCRIPT" pull castor
is "40 minutes without an answer: error" "$RC" 1
run env SSH_RC=1 bash "$SCRIPT" pull castor   # connected, and nothing to fetch
is "an answer ends well and clears the count" "$RC $(ls "$D" 2>/dev/null)" "0 "

exit $fail
