#!/usr/bin/env bash
# Tests for claude-transcript-vault: a transcript that was not linked is an error.
# Everything runs in a folder of its own, with HOME set to it and stand-ins for other programs.
# Run: bash ~/.dotfiles/bin/claude-transcript-vault.test.sh
set -uo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/claude-transcript-vault
mkdir -p /var/tmp/claude; T=$(mktemp -d /var/tmp/claude/claude-transcript-vault-test.XXXXXX)
trap 'chmod -R u+w "$T"; rm -rf -- "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }   # NAME BODY
run() { env HOME="$T/home" T="$T" PATH="$T/bin:$PATH" "$@" >> "$T/out" 2>&1; RC=$?; }
fail=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }

S=$T/home/.claude/projects/p V=$T/home/.local/share/claude-transcript-vault
mkdir -p "$S" "$V/p"; echo one > "$S/a.jsonl"
chmod 500 "$V/p"; run bash "$SCRIPT"
is "a link that fails is an error" "$RC" 1
is "it says how many" "$(grep -c '1 transcript(s) NOT linked' "$T/out")" 1
chmod 700 "$V/p"; run bash "$SCRIPT"
is "the next good run links it" "$RC $(stat -c %h "$S/a.jsonl")" "0 2"
run bash "$SCRIPT"
is "nothing new ends well" "$RC" 0

exit $fail
