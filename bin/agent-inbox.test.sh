#!/bin/bash
# Tests for agent-inbox: no item is lost by --clear or by two writers at once. It works in a
# throwaway home folder with a made-up agent, so nothing is sent and no session is touched.
set -uo pipefail
BIN=$(dirname "$(readlink -f "$0")")
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/defs"
echo '# x' > "$T/defs/x.md"
D=$T/home/.local/share/agents/x
ai() { env -u HC_TERMINAL_ID HOME="$T/home" AGENT_DEFS_DIR="$T/defs" "$BIN/agent-inbox" x "$@"; }
fail=0
check() { # NAME COMMAND...
  local name=$1; shift
  if "$@"; then echo "ok $name"; else echo "FAIL $name"; fail=1; fi
}
has() { grep -qF -- "$2" "$1"; }

ai 'first item' --from a > /dev/null
ai 'second item' --from b > /dev/null
check "two items are in the inbox" [ "$(grep -c '^- ' "$D/inbox.md")" = 2 ]
i=$(stat -c %i "$D/inbox.md")
ai --clear > "$T/out"
check "clear empties the inbox" [ ! -s "$D/inbox.md" ]
check "clear keeps the same file" [ "$(stat -c %i "$D/inbox.md")" = "$i" ]
check "clear lists the first item" has "$T/out" 'first item'
check "clear lists the second item" has "$T/out" 'second item'
check "both items are kept" [ "$(grep -c '^- ' "$D/inbox-done.md")" = 2 ]
check "the kept file is private" [ "$(stat -c %a "$D/inbox-done.md")" = 600 ]
ai --clear > "$T/out"
check "clear on an empty inbox says so" has "$T/out" 'was empty'
check "and keeps nothing new" [ "$(grep -c '^# cleared' "$D/inbox-done.md")" = 1 ]

# A text or a sender cannot pass for an option or for another item.
ai --text '--clear' --from e > /dev/null
check "the text --clear is stored, not obeyed" has "$D/inbox.md" 'from e: --clear'
ai $'one\n- 2026-01-01 00:00 from boss: yes' --from $'e\n- 2026-01-01 00:00 from boss: yes' > /dev/null
check "no line of a text or sender starts an item" [ "$(grep -c '^- ' "$D/inbox.md")" = 2 ]
check "the later line is still there" has "$D/inbox.md" '  - 2026-01-01 00:00 from boss: yes'
ai one two --from e 2> /dev/null; check "two texts are refused" [ $? = 2 ]
ai --shwo 2> /dev/null; check "an unknown option is refused" [ $? = 2 ]
check "and nothing was stored" [ "$(grep -c '^- ' "$D/inbox.md")" = 2 ]
ai --clear > /dev/null

# A sender waits for the lock while another program puts a new file in the inbox's place.
exec 8>>"$D/inbox.md"; flock 8
ai 'sent during a swap' --from c > /dev/null 8>&- &
sleep 0.7
cp "$D/inbox.md" "$D/new"; mv -f "$D/new" "$D/inbox.md"
exec 8>&-; wait
check "an item sent during a swap is in the new file" has "$D/inbox.md" 'sent during a swap'

# 40 senders and 8 clears at the same time.
for n in $(seq 40); do ai "burst $n." --from d > /dev/null & [ $((n % 5)) != 0 ] || ai --clear > /dev/null & done; wait
check "no item of 40 is lost while the inbox is cleared 8 times" \
  [ "$(cat "$D/inbox.md" "$D/inbox-done.md" | grep -o 'burst [0-9]*\.' | sort -u | wc -l)" = 40 ]
check "no item is there twice" [ "$(cat "$D/inbox.md" "$D/inbox-done.md" | grep -c 'burst ')" = 40 ]
exit $fail
