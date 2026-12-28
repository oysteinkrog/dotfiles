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

# The notice is typed (with Enter) only when the screen shows no dialog: Enter on a dialog picks
# its first choice. A fake hc shows the screen in $T/screen, the status in $T/state, and logs sends.
mkdir -p "$T/bin"
cat > "$T/bin/hc" <<EOF
#!/bin/bash
case \$1 in
  ls) echo '{"terminals":[{"address":"t5","name":"lane1","agent":"claude"}]}';;
  get) printf '{"state":"live","status":{"app":"claude-code","state":"%s"}}\n' "\$(cat "$T/state")";;
  read) [ -f "$T/screen" ] || exit 1; cat "$T/screen";;
  send) echo "\$2 \$3" >> "$T/sent";;
esac
EOF
chmod +x "$T/bin/hc"
hai() { env -u HC_TERMINAL_ID PATH="$T/bin:$PATH" HOME="$T/home" AGENT_DEFS_DIR="$T/defs" "$BIN/agent-inbox" "$@"; }
sends() { [ -f "$T/sent" ] && wc -l < "$T/sent" || echo 0; }
echo working > "$T/state"
printf '● done\n────\n❯ \n────\n' > "$T/screen"
hai lane1 'clear screen' > "$T/out"
check "a clear screen gets the notice" [ "$(sends)" = 1 ]
printf '● Task(build)\n Bash command\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n' > "$T/screen"
hai lane1 'over a helper dialog' > "$T/out"
check "a helper's permission dialog gets nothing typed" [ "$(sends)" = 1 ]
check "and says the item waits" has "$T/out" 'typed nothing'
check "the item is in the inbox" has "$T/home/.local/share/agents/lane1/inbox.md" 'over a helper dialog'
printf ' Which one?\n ❯ 1. Red\n   2. Blue\n' > "$T/screen"
hai lane1 'over a question' > /dev/null
check "a question's choices get nothing typed" [ "$(sends)" = 1 ]
printf ' Would you like to run the following command?\n › 1. Yes, proceed\n' > "$T/screen"
hai lane1 'over codex' > /dev/null
check "a Codex approval gets nothing typed" [ "$(sends)" = 1 ]
printf ' Which one?\n   1. Red\n ❯ 2. Blue\n' > "$T/screen"
hai lane1 'second choice' > /dev/null
check "a question with its second choice highlighted gets nothing typed" [ "$(sends)" = 1 ]
printf '╭──────╮\n│ Do you want to proceed?\n│ ❯ 1. Yes\n╰──────╯\n' > "$T/screen"
hai lane1 'boxed' > /dev/null
check "a dialog inside a box border gets nothing typed" [ "$(sends)" = 1 ]
printf '● Do you want to use A or B?\n  Do you want to keep it?\n❯ 1. fix the build\n● done\n────\n❯ \n────\n' > "$T/screen"
hai lane1 'prose and an old message' > /dev/null
check "plain text and an old numbered message above the input box don't hold it back" [ "$(sends)" = 2 ]
printf '────\n❯ \n────\n╔════╗\n║ Do you want to proceed?\n║ ❯ 1) Yes\n╚════╝\n' > "$T/screen"
hai lane1 'other border' > /dev/null
check "a dialog with another border and 1) below an old input box gets nothing typed" [ "$(sends)" = 2 ]
printf '────\n› Ask Codex to do anything\n' > "$T/screen"
hai lane1 'codex box' > /dev/null
check "a Codex screen gets nothing typed" [ "$(sends)" = 2 ]
printf '$ ls\nfile\n$ \n' > "$T/screen"
hai lane1 'bare shell' > /dev/null
check "a screen with no input box gets nothing typed" [ "$(sends)" = 2 ]
printf ' Resume a session\n ❯ yesterday: build fix\n   today: tests\n' > "$T/screen"
hai lane1 'picker' > /dev/null
check "a picker without numbers gets nothing typed" [ "$(sends)" = 2 ]
printf '● done\n────\n❯ \n────\n' > "$T/screen"
echo '' > "$T/state"
hai lane1 'no status' > /dev/null
check "a missing status gets nothing typed" [ "$(sends)" = 2 ]
echo working > "$T/state"
rm -f "$T/screen"
hai lane1 'unreadable' > /dev/null
check "a screen that can't be read gets nothing typed" [ "$(sends)" = 2 ]
printf '● done\n────\n❯ \n────\n' > "$T/screen"
echo blocked > "$T/state"
hai lane1 'blocked' > /dev/null
check "a blocked agent gets nothing typed" [ "$(sends)" = 2 ]
# A run that is going (urgent): the same check before typing.
echo working > "$T/state"
echo t5 > "$D/terminal"
exec 7>>"$D/run.lock"; flock 7
printf ' Do you want to proceed?\n ❯ 1. Yes\n' > "$T/screen"
hai x 'urgent over a dialog' --urgent 7>&- > "$T/out"
check "an urgent item over a dialog in a run types nothing" [ "$(sends)" = 2 ]
printf '● done\n────\n❯ \n────\n' > "$T/screen"
hai x 'urgent clear' --urgent 7>&- > /dev/null
check "an urgent item into a clear run is typed" [ "$(sends)" = 3 ]
exec 7>&-
exit $fail
