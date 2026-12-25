#!/usr/bin/env bash
# Tests for agent-log-collect: a page that was not published is an error, and is tried again.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/agent-log-collect.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/agent-log-collect
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/agent-log-collect-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

# ssh is a stand-in, so no other machine is asked.
fake ssh 'exit 0'
fake herdr-artifact 'echo "$1" >> "$T/calls"; exit ${PUBLISH_RC:-0}'
S=$T/home/.local/share/manager-agentic/manager-log
mkdir -p "$S" "$T/home/.local/share/agents/manager-agentic"; echo page-1 > "$S/id"
printf '{"ts":"%s","agent":"manager-agentic","host":"h","line":"did it","details":"how"}\n' "$(date +%FT%T%:z)" \
  > "$T/home/.local/share/agents/manager-agentic/log.jsonl"

run env PUBLISH_RC=1 bash "$SCRIPT"
is "a failed publish is an error" "$RC" 1
run env PUBLISH_RC=1 bash "$SCRIPT"
is "the same page is tried again and fails again" "$RC" 1
is "it was sent twice" "$(grep -c update "$T/calls")" 2
run env PUBLISH_RC=0 bash "$SCRIPT"
is "a good publish ends well" "$RC" 0
run env PUBLISH_RC=1 bash "$SCRIPT"
is "no change after a good publish: nothing to send" "$RC $(grep -c update "$T/calls")" "0 3"

exit $fail
