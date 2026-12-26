#!/bin/bash
# Tests for the functions in agent-run that decide whether an open Claude may be ended. sudo,
# pgrep, ps, hc and cat are replaced by shell functions, so no process is read and nothing starts.
set -uo pipefail
SRC=$(dirname "$(readlink -f "$0")")/agent-run
ODIR=$(mktemp -d) || exit 1
trap 'rm -rf "$ODIR"' EXIT
echo abc-1 > "$ODIR/sid"
# Only the functions under test, copied out of agent-run.
for f in look own_pids own_run_open has_background shell_free close_run pick_terminal; do
  sed -n "/^$f() {/,/^}/p" "$SRC"
done > "$ODIR/functions.sh"
. "$ODIR/functions.sh"
CALLER=$(id -un) AS=$CALLER T=t1
# Like a host with hidepid: another user's processes are hidden from the calling user.
# SUDO_OK=no: sudo itself fails. PS_OK=no: ps shows nothing. HIDDEN: a pid nobody can read.
sudo() { [ "$1 $2 $4" = "-n -u --" ] && [ "$SUDO_OK" = yes ] || return 9; local AS=$3; shift 4; "$@"; }
visible() { [ "$AS" = "${RUNAS:-$CALLER}" ]; }
pgrep() { visible && [ -n "$PIDS" ] && [ "$5" = "--session-id abc-1" ] && printf '%s\n' $PIDS; }
ps() { # -u: all of the user; -o ppid=: the parent; else the process itself and its children
  if [ "$1" = -u ]; then
    visible && [ "$PS_OK" = yes ] &&
      printf '%s\n' " 4242 $COMM" " 4300 bash" " 4301 herdr-core" "$OTHER"
    return
  fi
  visible && [ "$PS_OK" = yes ] || return 1
  [ "$1" != -ww ] || shift
  if [ "$2" = ppid= ]; then case $4 in 4242) echo " 41";; 41) echo " $SHELL_PID";; *) echo " 1";; esac; return; fi
  echo " 4242   41 $COMM $COMM --x"; local k; for k in $KIDS; do echo " 5000 4242 $k $k"; done
  [ -z "$KID" ] || echo " 5001 4242 $KID"
}
hc() { echo '{"pid":40}'; }
cat() {
  case $1 in
    "/proc/$HIDDEN/comm") return 1 ;;
    /proc/*/comm) visible || return 1; echo "$COMM" ;;
    *) command cat "$@" ;;
  esac
}
fail=0
check() { # NAME WANT COMMAND...
  local got=no name=$1 want=$2; shift 2
  "$@" && got=yes
  if [ "$got" = "$want" ]; then echo "ok $name"; else echo "FAIL $name: got $got, want $want"; fail=1; fi
}
reset() { PIDS=4242 COMM=2.1.358 KIDS= KID= OTHER= HIDDEN=none SHELL_PID=40 SUDO_OK=yes PS_OK=yes; }
for RUNAS in "" mgr-x; do
  who=${RUNAS:-same user}
  reset; check "$who: own run open" yes own_run_open
  check "$who: no background job" no has_background abc-1
  for KIDS in bash python curl node "agent-hub-chann zsh"; do
    check "$who: child $KIDS is busy" yes has_background abc-1
  done
  reset; KIDS=agent-hub-chann; check "$who: only the Agent Hub channel" no has_background abc-1
  SHIM="uv              uv run --directory tools/mcp-gateway-shim main.py"
  reset; KIDS=agent-hub-chann KID="$SHIM whatsapp"; check "$who: an MCP shim" no has_background abc-1
  for KID in "uv uv run train.py" "$SHIM whatsapp; sleep 9" "bash bash -c uv run --directory tools/mcp-gateway-shim main.py whatsapp"; do
    check "$who: not a shim: $KID" yes has_background abc-1
  done
  reset; KIDS=bash KID="$SHIM whatsapp"; check "$who: a shim and a shell" yes has_background abc-1
  reset; COMM=claude; check "$who: named claude" yes own_run_open
  reset; COMM=bash; check "$who: only a shell matches" no own_run_open
  reset; PIDS=; check "$who: no process" no own_run_open
  # What cannot be seen is never ended.
  check "$who: no process counts as background" yes has_background abc-1
  reset; check "$who: another session id counts as background" yes has_background abc-2
  check "$who: no session id counts as background" yes has_background ""
  reset; PS_OK=no; check "$who: ps fails counts as background" yes has_background abc-1
  for PIDS in "4242 4243" "4243 4242"; do
    HIDDEN=4243; check "$who: $PIDS, one cannot be read: not ours to end" no own_run_open
    check "$who: $PIDS, one cannot be read: counts as background" yes has_background abc-1
  done
done
RUNAS=
reset; SHELL_PID=39; check "same user: the run is in another terminal" no own_run_open
reset; PS_OK=no; check "same user: parents cannot be read" no own_run_open
RUNAS=mgr-x
reset
for OTHER in " 5500 claude" " 5500 2.1.358" " 5500 aiolos-rc" " 5500 node"; do
  check "mgr-x: a second Claude,$OTHER" no own_run_open
done
reset; PIDS="4242 5500" OTHER=" 5500 claude"
check "mgr-x: a second Claude that names our session id" no own_run_open
reset; PS_OK=no; check "mgr-x: ps fails, not ours to end" no own_run_open
reset; SUDO_OK=no; check "mgr-x: sudo fails, not ours to end" no own_run_open
check "mgr-x: sudo fails, counts as background" yes has_background abc-1
# The start line is typed only when the shell runs nothing. An unknown shell is not free.
free_with() ( pgrep() { [ "$1 $2" = "-P 40" ] && [ -n "$KIDS" ] && echo "$KIDS"; }; shell_free t1 )
KIDS=; check "a shell without a child is free" yes free_with
KIDS=5000; check "a shell with a child is busy" no free_with
free_gone() ( hc() { return 1; }; shell_free t1 )
check "a terminal that is gone is not free" no free_gone
# Which terminal a run takes. TERMS: "terminal name label app", one per line.
NAME=job-x
pick() ( # WANT TERMS
  hc() { command grep "^$2 " <<<"$TERMS" | { read -r _ n l a st && printf '{"name":"%s","labels":{"herdr.agent":"%s"},"status":{"app":"%s"},"state":"%s"}' "$n" "$l" "$a" "${st:-live}"; }; }
  has_claude() { [ "$(hc get "$1" --json | jq -r .status.app)" = claude-code ]; }
  TERMS=$2; [ "$(pick_terminal $(cut -d' ' -f1 <<<"$TERMS"))" = "$1" ] )
check "a restored session is used, no new tab" yes pick t1 "t1 job-x-c064 - claude-code"
check "a restored session wins over the agent's empty shell" yes pick t2 $'t1 job-x job-x fish\nt2 job-x-c064 - claude-code'
check "an open run wins over a restored session" yes pick t2 $'t1 job-x-c064 - claude-code\nt2 other job-x claude-code'
check "the agent's empty shell is used" yes pick t1 "t1 job-x job-x fish"
check "a restored shell without Claude is not taken" yes pick "" "t1 job-x-c064 - fish"
check "another agent with a longer name is not taken" yes pick "" "t1 job-x-next - claude-code"
check "a tab that Oystein opened is not taken" yes pick "" "t1 notes - claude-code"
check "an ended terminal is not taken" yes pick "" "t1 job-x-c064 - claude-code exited"
# The end of a run: result exits before end_claude unless both checks are good.
SID=abc-1 WHY=timer START=0
as_target() { [ -z "$FINISH" ] || echo "$FINISH"; return "$FINISH_RC"; }
result() { exit 0; }
end_claude() { touch "$ODIR/ended"; }
ended() { FINISH=$1 FINISH_RC=${2:-0}; rm -f "$ODIR/ended"; (close_run); [ -e "$ODIR/ended" ]; }
for RUNAS in "" mgr-x; do
  who="${RUNAS:-same user}, end of a run"
  reset; check "$who: idle and ours" yes ended ""
  check "$who: a reason to stay open" no ended "state file not updated"
  check "$who: the finish step fails without a word" no ended "" 1
  reset; KIDS=python; check "$who: a job runs" no ended ""
  reset; PS_OK=no; check "$who: ps fails" no ended ""
  reset; PIDS=; check "$who: the Claude is not found" no ended ""
done
reset; SUDO_OK=no; check "mgr-x, end of a run: sudo fails" no ended ""
# The brief: ee pack runs once and its answer serves 4 hours, unless the agent file is newer.
B=$ODIR/brief; mkdir -p "$B/bin" "$B/defs" "$B/home"
printf '## Loop\nlook around\n' > "$B/defs/x.md"; touch -d '1 day ago' "$B/defs/x.md"
printf '#!/bin/bash\n[ "$1" = pack ] || { echo resume; exit 0; }\necho x >> "%s/calls"\n[ ! -e "%s/broken" ] || exit 1\necho "memory $(wc -l < "%s/calls")"\n' "$B" "$B" "$B" > "$B/bin/ee"; chmod +x "$B/bin/ee"
D=$B/home/.local/share/agents/x; mkdir -p "$D"
brief() { # WANT-CALLS WANT-TEXT
  env -u SUDO_USER HOME="$B/home" AGENT_DEFS_DIR="$B/defs" PATH="$B/bin:$PATH" bash "$SRC" --inner brief x
  [ "$(wc -l < "$B/calls")" = "$1" ] && grep -qx "$2" "$D/brief.md" && [ ! -s "$D/pack.md.new" ]
}
check "brief: the first run asks ee pack" yes brief 1 "memory 1"
check "brief: the next run uses the answer again" yes brief 1 "memory 1"
touch -d '5 hours ago' "$D/pack.md"; check "brief: after 5 hours it asks again" yes brief 2 "memory 2"
touch -d '1 minute' "$B/defs/x.md"; check "brief: a newer agent file asks again" yes brief 3 "memory 3"
touch -d '1 day ago' "$B/defs/x.md"; touch -d '5 hours ago' "$D/pack.md"; touch "$B/broken"
check "brief: when ee pack fails, the old answer stays" yes brief 4 "memory 3"
exit $fail
