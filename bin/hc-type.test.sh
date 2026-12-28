#!/bin/bash
# Tests for hc-type: it types only where Enter can't answer a dialog. A fake hc reports the pid,
# program and status from files, shows the screen in a file and logs sends and keys; the shells it
# checks are real throwaway shells on their own terminals (script makes one). Nothing reaches a
# real terminal.
set -uo pipefail
BIN=$(dirname "$(readlink -f "$0")")
T=$(mktemp -d) || exit 1
kids=()
# End each test shell's whole session (script makes a new one per shell). Never with an empty or
# own session id: pkill -s "" or -s 0 would mean this test's own session.
cleanup() {
  local k s me
  me=$(ps -o sid= -p $$ | tr -d ' ')
  for k in "${kids[@]}"; do
    s=$(pgrep -P "$k" | head -n 1)
    [ -n "$s" ] && s=$(ps -o sid= -p "$s" | tr -d ' ')
    case $s in ''|0|"$me") ;; *) pkill -KILL -s "$s" 2>/dev/null;; esac
    kill "$k" 2>/dev/null
  done
  rm -rf "$T"
}
trap cleanup EXIT
mkdir -p "$T/bin"
cat > "$T/bin/hc" <<EOF
#!/bin/bash
case \$1 in
  get) printf '{"pid":%s,"status":{"app":"%s","state":"%s"}}\n' "\$(cat "$T/pid")" "\$(cat "$T/app")" "\$(cat "$T/state")";;
  read) [ -f "$T/screen" ] || exit 1; cat "$T/screen";;
  send) echo "\$2 \$3" >> "$T/sent";;
  keys) echo "\$2 \$3" >> "$T/keys";;
  *) exit 1;;
esac
EOF
chmod +x "$T/bin/hc"
fail=0
check() { if "${@:2}"; then echo "ok $1"; else echo "FAIL $1"; fail=1; fi; }
ht() { PATH="$T/bin:$PATH" "$BIN/hc-type" "$@" 2> "$T/err"; }
sends() { [ -f "$T/sent" ] && wc -l < "$T/sent" || echo 0; }
keys() { [ -f "$T/keys" ] && wc -l < "$T/keys" || echo 0; }
echo working > "$T/state"; echo claude-code > "$T/app"; echo 1 > "$T/pid"

# Into Claude: only over its input box.
printf '● done\n────\n❯ \n────\n' > "$T/screen"
ht t5 'hello'; check "the input box: typed, exit 0" [ $? = 0 ] && check "one send" [ "$(sends)" = 1 ]
LC_ALL=C ht t5 'hello'; check "also when called in the C locale" [ $? = 0 ] && check "two sends" [ "$(sends)" = 2 ]
printf ' Do you want to proceed?\n ❯ 1. Yes\n   2. No\n' > "$T/screen"
ht t5 'hello'; check "a permission dialog: exit 1" [ $? = 1 ]
check "and it says why" grep -q 'a dialog or question is on the screen' "$T/err"
printf '   1. Red\n ❯ 2. Blue\n' > "$T/screen"
ht t5 'hello'; check "the cursor on choice 2: exit 1" [ $? = 1 ]
printf '────\n› compare ❯ and ›\n' > "$T/screen"
ht t5 'hello'; check "a Codex line with ❯ in its text: exit 1" [ $? = 1 ]
printf 'output\n❯ \n' > "$T/screen"
ht t5 'hello'; check "a ❯ line without the border: exit 1" [ $? = 1 ]
echo blocked > "$T/state"; printf '────\n❯ \n────\n' > "$T/screen"
ht t5 'hello'; check "a blocked agent: exit 1" [ $? = 1 ]
echo working > "$T/state"; echo '' > "$T/app"
ht t5 'hello'; check "a program that is not Claude Code (its shell prompt is a ❯): exit 1" [ $? = 1 ]
echo claude-code > "$T/app"
ht t5; check "a missing text is a usage error" [ $? = 64 ]
check "nothing typed in any of these" [ "$(sends)" = 2 ]

# Into a shell: only when the shell itself waits at its prompt.
# shell NAME INPUT: an interactive bash on its own terminal, fed INPUT; sets $pid to it.
shell() {
  SHELL=/bin/bash script -qfc 'exec bash --norc --noprofile -i' /dev/null \
    < <(printf '%b' "$2"; sleep 60) >/dev/null 2>&1 & kids+=($!)
  pid=
  for _ in $(seq 50); do pid=$(pgrep -P "${kids[-1]}" -x bash) && break; sleep 0.1; done
  sleep 0.5
}
shell idle ''; idle=$pid
echo "$idle" > "$T/pid"
ht --shell t6 'bash /x/launch.sh'; check "an idle shell: typed" [ $? = 0 ]
check "three sends now" [ "$(sends)" = 3 ]
check "and it cleared the input line first" [ "$(keys)" = 1 ]
shell busy 'sleep 60\n'
echo "$pid" > "$T/pid"
ht --shell t6 'bash /x/launch.sh'; check "a shell running a program in the foreground: exit 1" [ $? = 1 ]
check "and no ctrl+c was sent to that program" [ "$(keys)" = 1 ]
shell bg 'sleep 60 &\n'
echo "$pid" > "$T/pid"
ht --shell t6 'bash /x/launch.sh'; check "a shell with only a background job: typed" [ $? = 0 ]
check "four sends now" [ "$(sends)" = 4 ]
SHELL=/bin/bash script -qfc 'exec bash -c "read -r -p Delete? _"' /dev/null < <(sleep 60) >/dev/null 2>&1 & kids+=($!)
for _ in $(seq 50); do pid=$(pgrep -P "${kids[-1]}" -x bash) && break; sleep 0.1; done
echo "$pid" > "$T/pid"
ht --shell t6 'bash /x/launch.sh'; check "a script waiting at read: exit 1" [ $? = 1 ]
check "and it says why" grep -q 'the shell runs a command' "$T/err"
sleep 60 >/dev/null 2>&1 & kids+=($!)
echo "${kids[-1]}" > "$T/pid"
ht --shell t6 'bash /x/launch.sh'; check "a program that is not a shell: exit 1" [ $? = 1 ]
echo 'null' > "$T/pid"
ht --shell t6 'bash /x/launch.sh'; check "no pid: exit 1" [ $? = 1 ]
printf '#!/bin/bash\nexit 3\n' > "$T/bin/pgrep"; chmod +x "$T/bin/pgrep"
echo "$idle" > "$T/pid"
ht --shell t6 'bash /x/launch.sh'; check "pgrep fails: exit 1" [ $? = 1 ]
rm "$T/bin/pgrep"
check "nothing typed in any of these" [ "$(sends)" = 4 ]

# A failed hc send: exit 2, so the caller knows part may be typed.
printf '#!/bin/bash\ncase $1 in send) echo boom >&2; exit 1;; *) exec %q "$@";; esac\n' "$T/bin/hc.real" > "$T/bin/hc.fail"
mv "$T/bin/hc" "$T/bin/hc.real"; mv "$T/bin/hc.fail" "$T/bin/hc"; chmod +x "$T/bin/hc"
printf '● done\n────\n❯ \n────\n' > "$T/screen"
ht t5 'hello'; check "a failed hc send: exit 2" [ $? = 2 ]
check "with one clean line on stderr" [ "$(wc -l < "$T/err")" = 1 ]
exit $fail
