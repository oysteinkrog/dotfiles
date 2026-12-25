#!/usr/bin/env bash
# claude-persist: keep a list of open interactive Claude Code sessions and
# resume them in the terminal mux server (wezterm or Frankenterm) after a reboot.
#
#   claude-persist.sh hook-start      SessionStart hook (JSON on stdin)
#   claude-persist.sh hook-end        SessionEnd hook (JSON on stdin)
#   claude-persist.sh capture [UNIT]  record the sessions running right now,
#                                     optionally only those inside a systemd
#                                     user unit (e.g. wezterm-mux.service)
#   claude-persist.sh snapshot        save the mux server's tab order (systemd
#                                     timer and ExecStop run this)
#   claude-persist.sh plan            print sessions and tabs to resume (cwd, title,
#                                     command)
#   claude-persist.sh panes           print what snapshot records for each mux
#                                     pane (window, pane, kind, cwd, arg); read-only
#   claude-persist.sh restore         resume every recorded session into the running
#                                     mux server with `frankenterm-gui cli`
#   claude-persist.sh list            show recorded sessions
#   claude-persist.sh forget KEY      drop one entry (file name without .json)
#   claude-persist.sh resume-cmd FILE print the bash command that resumes the
#                                     session of entry FILE (no claude-tab-run)
#   claude-persist.sh respawn FILE [WINDOW]
#                                     resume entry FILE in a new tab, print its pane
#   claude-persist.sh restore-hc      resume the sessions that ran in herdr-core
#                                     (hc) terminals (claude-persist-hc.service,
#                                     after hc-core.service starts)
#
# Sessions that run inside herdr-core are recorded with an "hc" field (terminal,
# name, space, tab). plan and the late resume skip them, so the Frankenterm mux
# never opens them; restore-hc puts each one back in its old space and tab.
#
# Resumed tabs run under claude-tab-run (~/bin), so claude-version-restart can
# restart a session in the same pane after a Claude Code update.
#
# State: ~/.local/state/claude-persist/sessions/<session_id>@<folder>.json,
# tab-order (the last saved tab order of the mux server), panes (what ran in
# each pane: Claude, opencode, a shell or another program, and its folder) and
# live (the session ids whose Claude was running at the last snapshot).
# Plain shell and opencode tabs come back too: a shell reopens in its folder,
# opencode resumes its session with `opencode -s <id>` (or starts fresh in the
# folder when no session id is found).
# The key includes the folder because one session id can be open in two
# folders (sessions copied between projects keep their id).
# Set CLAUDE_PERSIST=0 in a session's environment to keep it off the list.
# Only sessions a person started in a terminal are kept: Agent SDK sessions
# (entrypoint sdk-cli, e.g. the smart-translation tool) are skipped. On
# 2026-10-07 about 1000 of those were on the list and a reboot resumed 209.
# plan resumes at most CLAUDE_PERSIST_MAX sessions (default 40).

set -u

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/claude-persist"
SESS_DIR="$STATE_DIR/sessions"
CLAUDE_SESSIONS="$HOME/.claude/sessions"   # Claude writes <pid>.json here per process
FT_CLI="$HOME/.local/bin/frankenterm-gui"
MUX_UNIT=frankenterm-mux.service
TAB_ORDER="$STATE_DIR/tab-order"
PANES="$STATE_DIR/panes"
LIVE="$STATE_DIR/live"
OPENCODE_DB="${OPENCODE_DB:-$HOME/.local/share/opencode/opencode.db}"
AIOLOS_RC="$HOME/.config/aiolos-rc/aiolos-rc"
# Runs a tab's resume command, and runs it again in the same pane when
# claude-version-restart restarts the session (see that script).
TAB_RUN="${CLAUDE_TAB_RUN_BIN:-$HOME/bin/claude-tab-run}"
# full path: at boot the mux server may not have ~/.local/bin on PATH
CLAUDE_BIN="${CLAUDE_PERSIST_BIN:-$(command -v claude || echo "$HOME/.local/bin/claude")}"
# Prints the Agent Hub channel flag (see that script; AGENT_HUB_CHANNEL=0 turns it off)
CHANNEL_ARGS="${CLAUDE_CHANNEL_ARGS_BIN:-$HOME/bin/claude-channel-args}"
# The herdr-core (hc) terminal of Claude process $1, as JSON {terminal, name},
# when it runs in one. Prints nothing otherwise.
HC_BIN="${CLAUDE_PERSIST_HC_BIN:-$HOME/.local/bin/herdr-core}"
HERDR_APP_BIN="${CLAUDE_PERSIST_HERDR_APP_BIN:-herdr-app}"
hc_info() {
  local env term name
  env=$(tr '\0' '\n' < "/proc/$1/environ" 2>/dev/null) || return 0
  term=$(sed -n 's/^HC_TERMINAL_ID=//p' <<<"$env" | head -1)
  [ -n "$term" ] || return 0
  # The herdr app shows a terminal only when it has a herdr.space label, so keep
  # that too: restore-hc puts the session back in the same space.
  # The tab too, so the session goes back into its named tab: most terminals
  # carry no herdr.tab label, so ask the open herdr window (once per run).
  # When hc or the herdr app does not answer, still print the terminal, but
  # return 1: the snapshot must then keep what it saved before. hc prints its
  # errors as JSON on stdout, which reads as "no name, no space, no tab". On
  # 2026-11-22 the last snapshot before a reboot ran while hc went down and
  # wrote that over 6 of 7 sessions, so restore-hc lost their space and tab.
  local got space="" tab="" rc=0
  if got=$("$HC_BIN" get "$term" --json 2>/dev/null) && jq -e '.address' <<<"$got" >/dev/null 2>&1; then
    name=$(jq -r '.name // empty' <<<"$got" 2>/dev/null)
    space=$(jq -r '.labels["herdr.space"] // empty' <<<"$got" 2>/dev/null)
    tab=$(jq -r '.labels["herdr.tab"] // empty' <<<"$got" 2>/dev/null)
  else
    name="" rc=1
  fi
  if [ -z "$tab" ] && [ -n "$space" ]; then
    [ -n "${HC_APP_LS+x}" ] || HC_APP_LS=$(timeout 5 "$HERDR_APP_BIN" ls 2>/dev/null || true)
    if jq -e '.spaces' <<<"$HC_APP_LS" >/dev/null 2>&1; then
      tab=$(jq -r --arg t "$term" '[.spaces[]?.tabs[]? | select(any(.terminals[]?; .terminal == $t)) | .id][0] // empty' \
        <<<"$HC_APP_LS" 2>/dev/null)
    else
      rc=1
    fi
  fi
  jq -cn --arg t "$term" --arg n "$name" --arg s "$space" --arg b "$tab" \
    '{terminal:$t, name:(if $n == "" then null else $n end), space:(if $s == "" then null else $s end),
      tab:(if $b == "" then null else $b end)}'
  return $rc
}

# Did entry $1 run outside the Frankenterm mux? herdr-core sessions come back
# through restore-hc, never through plan. "herdr" marks the old herdr server
# (removed 2026-11-19); such entries are not resumed anywhere.
runs_elsewhere() {
  [ "$(jq -r 'has("herdr") or has("hc")' "$1" 2>/dev/null)" = true ]
}

# Claude's project folder name for a cwd: every non-alphanumeric char becomes '-'.
project_slug() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }

entry_file() { printf '%s/%s@%s.json' "$SESS_DIR" "$1" "$(project_slug "$2")"; }

parent_of() { awk '{print $4}' "/proc/$1/stat" 2>/dev/null; }

# Walk up from the hook process to the Claude process that ran it. The process
# name is not reliable (it is the version number, or ld-linux), so look for
# the per-process file Claude keeps in ~/.claude/sessions.
find_claude_pid() {
  local p=$PPID
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do
    [ -f "$CLAUDE_SESSIONS/$p.json" ] && { echo "$p"; return 0; }
    p=$(parent_of "$p")
  done
  return 1
}

# Was this Claude process started by a person in a terminal? Agent SDK runs
# (entrypoint sdk-cli or sdk-*) also report kind=interactive, but they belong
# to the program that drove them and must never get their own tab back.
started_in_terminal() {
  local e; e=$(jq -r '.entrypoint // empty' "$CLAUDE_SESSIONS/$1.json" 2>/dev/null)
  [ -z "$e" ] || [ "$e" = cli ]
}

# The entrypoint of the first message in a transcript (cli, sdk-cli, ...).
transcript_entrypoint() {
  grep -a -m1 -o '"entrypoint":"[^"]*"' "$1" 2>/dev/null | cut -d'"' -f4
}

# Is this pid a live Claude process for the given session id? A sessions file
# older than this boot is left over from a killed Claude, and its pid may now
# belong to another process, so it does not count.
BOOT_TIME=$(awk '/^btime/{print $2}' /proc/stat)
claude_alive() {
  local pid=$1 sid=$2
  [ -n "$sid" ] && [ "$pid" -gt 0 ] 2>/dev/null && [ -d "/proc/$pid" ] || return 1
  if [ -f "$CLAUDE_SESSIONS/$pid.json" ]; then
    [ "$(stat -c %Y "$CLAUDE_SESSIONS/$pid.json")" -ge "$BOOT_TIME" ] \
      && [ "$(jq -r '.sessionId // empty' "$CLAUDE_SESSIONS/$pid.json" 2>/dev/null)" = "$sid" ]
  else
    [ "$(claude_cmdline_sid "$pid")" = "$sid" ]
  fi
}

# The session id of a running Claude process that has no ~/.claude/sessions
# file, from its command line (--resume ID, -r ID or --session-id ID). On
# 2026-10-30 a Claude 2.1.312 resumed by `respawn` wrote only
# <pid>.<hash>.key there, no <pid>.json, and every check here missed it.
# Prints nothing for a process that is not Claude or has no id on its line.
claude_cmdline_sid() {
  local pid=$1 i exe
  local -a argv
  exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
  mapfile -d '' -t argv < "/proc/$pid/cmdline" 2>/dev/null
  case "$exe" in
    */claude/versions/*) ;;
    *) [ "${argv[0]##*/}" = claude ] 2>/dev/null || return 0 ;;
  esac
  for ((i = 1; i < ${#argv[@]}; i++)); do
    case "${argv[$i]}" in
      -r|--resume|--session-id) printf '%s\n' "${argv[$((i + 1))]:-}"; return 0 ;;
      --resume=*|--session-id=*) printf '%s\n' "${argv[$i]#*=}"; return 0 ;;
    esac
  done
}

# The systemd user unit a process runs in, e.g. frankenterm-mux.service, or
# nothing for a process in a scope (claude.slice/claude-<pid>.scope). Look only
# below user@<uid>.service: that segment is the user manager itself, and
# `systemctl --user is-active user@1000.service` says inactive, which made
# hook_end keep every entry from 2026-10-03 on.
unit_of() {
  local cg; cg=$(sed -n 's#^0::##p' "/proc/$1/cgroup" 2>/dev/null)
  cg=${cg#*/user@*.service/}
  [[ "/$cg" =~ /([^/]+\.service)(/|$) ]] && printf '%s\n' "${BASH_REMATCH[1]}"
}

# Print the Claude flags worth keeping on resume, one per line. Dropped:
# session picking (--resume, --continue, --session-id), headless flags, the
# initial prompt, and what the aiolos-rc wrapper adds by itself on every start
# (its temporary --settings file and --dangerously-skip-permissions).
keep_flags() {
  local pid=$1 via_wrapper=$2
  local -a argv
  mapfile -d '' -t argv < "/proc/$pid/cmdline"
  local i=1 a v
  while [ $i -lt ${#argv[@]} ]; do
    a=${argv[$i]}
    case "$a" in
      --dangerously-skip-permissions)
        [ "$via_wrapper" = 1 ] || printf '%s\n' "$a" ;;
      --allow-dangerously-skip-permissions|--verbose|--ide|--chrome|--no-chrome)
        printf '%s\n' "$a" ;;
      --settings)
        i=$((i + 1)); v=${argv[$i]:-}
        case "$v" in */aiolos-rc-settings.*|*/aiolos-rc/override.settings.json) ;; *) printf '%s\n%s\n' "$a" "$v" ;; esac ;;
      --model|--permission-mode|--add-dir|--agent|--mcp-config|--effort|--fallback-model|--append-system-prompt|--allowedTools|--allowed-tools|--disallowedTools|--disallowed-tools|--plugin-dir)
        printf '%s\n' "$a"
        i=$((i + 1)); [ $i -lt ${#argv[@]} ] && printf '%s\n' "${argv[$i]}" ;;
      --model=*|--permission-mode=*|--add-dir=*|--agent=*|--mcp-config=*|--effort=*|--fallback-model=*)
        printf '%s\n' "$a" ;;
      -r|--resume|--session-id)
        # optional value: skip it unless it is another flag
        if [ $((i + 1)) -lt ${#argv[@]} ] && [ "${argv[$((i + 1))]#-}" = "${argv[$((i + 1))]}" ]; then i=$((i + 1)); fi ;;
    esac
    i=$((i + 1))
  done
}

# If Claude was started by the aiolos-rc wrapper, print the wrapper's routing
# options (--no-pin, or --account X), one per line, and return 0.
wrapper_mode() {
  local pp; pp=$(parent_of "$1")
  local -a argv
  mapfile -d '' -t argv < "/proc/$pp/cmdline" 2>/dev/null || return 1
  local i found=0
  for ((i = 0; i < ${#argv[@]}; i++)); do
    [ "$found" = 0 ] && { [[ "${argv[$i]}" == */aiolos-rc ]] && found=1; continue; }
    case "${argv[$i]}" in
      --no-pin) printf '%s\n' --no-pin ;;
      --account) printf '%s\n%s\n' --account "${argv[$((i + 1))]:-}"; i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  [ "$found" = 1 ]
}

# Write the entry for one live Claude process.
record() {
  local pid=$1 sid=$2 cwd=$3 name=${4:-}
  local via=0 launcher='[]' flags transcript pane
  if wrapper_mode "$pid" >/dev/null; then
    via=1
    launcher=$( { printf '%s\n' "$AIOLOS_RC"; wrapper_mode "$pid"; } | jq -R . | jq -s .)
  fi
  flags=$(keep_flags "$pid" "$via" | jq -R . | jq -s .)
  transcript="$HOME/.claude/projects/$(project_slug "$cwd")/$sid.jsonl"
  # A session that changed folder reports the new folder, but its transcript
  # stays in the project folder it started in, and --resume only finds it from
  # there. Record that folder instead. On 2026-10-30 manager-CTO (started in
  # ~/work/ifkb, later in ~/work/cto-review/work) was dropped at boot with
  # "no transcript".
  if [ ! -s "$transcript" ]; then
    local -a found=("$HOME"/.claude/projects/*/"$sid".jsonl)
    if [ ${#found[@]} -eq 1 ] && [ -s "${found[0]}" ]; then
      # The transcript's first cwd is not always its project folder: a session
      # copied from another project starts with that project's cwd (2026-11-25,
      # first cwd ~/work/ifkb in a ~/work/if-admin transcript). Take the first
      # recorded cwd whose slug is the folder the transcript lives in.
      local home want c
      want=$(basename "$(dirname "${found[0]}")") home=
      while IFS= read -r c; do
        [ -d "$c" ] && [ "$(project_slug "$c")" = "$want" ] && { home=$c; break; }
      done < <(grep -a -o '"cwd":"[^"]*"' "${found[0]}" | cut -d'"' -f4 | awk '!s[$0]++')
      [ -n "$home" ] && cwd=$home transcript=${found[0]}
    fi
  fi
  # the mux pane the session runs in, to put its tab back in the same place
  pane=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | sed -n 's/^WEZTERM_PANE=//p' | head -1)
  # In herdr-core, the hc terminal instead: the mux pane is meaningless there.
  local hc; hc=$(hc_info "$pid")
  [ -n "$hc" ] && pane=""
  mkdir -p "$SESS_DIR"
  local f; f=$(entry_file "$sid" "$cwd"); RECORDED=$f
  # hc did not answer: keep what was saved for the same terminal (see hc_info).
  if [ -n "$hc" ] && [ "$(jq -r '[.name, .space, .tab] | all(. == null)' <<<"$hc")" = true ] && [ -f "$f" ] \
     && [ "$(jq -r '.hc.terminal // empty' "$f" 2>/dev/null)" = "$(jq -r .terminal <<<"$hc")" ]; then
    hc=$(jq -c '.hc' "$f")
  fi
  jq -n --arg sid "$sid" --arg cwd "$cwd" --arg transcript "$transcript" --arg name "$name" \
        --argjson pid "$pid" --argjson flags "$flags" --argjson launcher "$launcher" \
        --arg started "$(date -Is)" --arg pane "$pane" --arg hc "$hc" \
        '{session_id:$sid, cwd:$cwd, name:$name, transcript:$transcript, pid:$pid,
          pane:(if $pane == "" then null else ($pane | tonumber) end),
          launcher:$launcher, flags:$flags, started:$started}
         + (if $hc == "" then {} else {hc:($hc | fromjson)} end)' \
    > "$f.tmp" && mv "$f.tmp" "$f" || return
  # Drop other entries of this session that point at a transcript that does not
  # exist: they came from the old folder lookup and would resume nothing.
  [ -s "$transcript" ] || return 0
  local o
  for o in "$SESS_DIR/$sid@"*.json; do
    [ "$o" = "$f" ] || [ ! -f "$o" ] && continue
    [ -s "$(jq -r '.transcript // empty' "$o" 2>/dev/null)" ] || rm -f "$o"
  done
}

hook_start() {
  local input sid cwd pid kind name
  input=$(cat)
  [ "${CLAUDE_PERSIST:-1}" = "0" ] && return 0
  sid=$(jq -r '.session_id // empty' <<<"$input")
  cwd=$(jq -r '.cwd // empty' <<<"$input")
  [ -n "$sid" ] && [ -n "$cwd" ] || return 0
  pid=$(find_claude_pid) || return 0
  kind=$(jq -r '.kind // empty' "$CLAUDE_SESSIONS/$pid.json" 2>/dev/null)
  [ "$kind" = "interactive" ] || return 0
  started_in_terminal "$pid" || return 0
  name=$(jq -r '.name // empty' "$CLAUDE_SESSIONS/$pid.json" 2>/dev/null)
  record "$pid" "$sid" "$cwd" "$name"
}

hook_end() {
  local input sid cwd reason f unit
  input=$(cat)
  sid=$(jq -r '.session_id // empty' <<<"$input")
  cwd=$(jq -r '.cwd // empty' <<<"$input")
  reason=$(jq -r '.reason // empty' <<<"$input")
  [ -n "$sid" ] && [ -n "$cwd" ] || return 0
  # The entry for this cwd, plus any other entry of this session and Claude
  # process: a session that changed folder has one per folder, and the one
  # left behind would come back at boot.
  local cpid g; cpid=$(find_claude_pid) || cpid=""
  local -a files=()
  f=$(entry_file "$sid" "$cwd"); [ -f "$f" ] && files+=("$f")
  if [ -n "$cpid" ]; then
    for g in "$SESS_DIR/$sid"@*.json; do
      [ -e "$g" ] && [ "$g" != "$f" ] || continue
      [ "$(jq -r '.pid // 0' "$g")" = "$cpid" ] && files+=("$g")
    done
  fi
  [ ${#files[@]} -gt 0 ] || return 0
  # Keep the entries when the mux server the session ran under is gone. A
  # Claude in its own scope can outlive its mux by a few seconds, and when the
  # restarted mux is already active the checks below see a normal exit. On
  # 2026-10-12 that dropped kpp one second after the mux came back.
  local cur stamp; cur=$(mux_pid)
  for g in "${files[@]}"; do
    stamp=$(jq -r '.mux // empty' "$g")
    [ -n "$stamp" ] && [ "$stamp" != "$cur" ] && return 0
  done
  # Keep the entry when the session dies because the machine or its mux
  # server is going down; drop it on a normal exit.
  [ "$(systemctl is-system-running 2>/dev/null)" = "stopping" ] && return 0
  # The session also dies when the mux server stops, crashes or is OOM-killed,
  # because its terminal goes away. Sessions started by aiolos-rc run in their
  # own scope (claude-<pid>.scope), so check the mux unit itself; activating
  # covers the wait before systemd restarts it.
  case "$(systemctl --user is-active "$MUX_UNIT" 2>/dev/null)" in
    deactivating|inactive|failed|activating) return 0 ;;
  esac
  # Older sessions run inside the mux unit itself. The hook runs in the same
  # cgroup as its Claude process; use our own pid, because Claude may already
  # have removed ~/.claude/sessions/<pid>.json.
  unit=$(unit_of $$)
  if [ -n "${unit:-}" ]; then
    case "$(systemctl --user is-active "$unit" 2>/dev/null)" in
      deactivating|inactive|failed) return 0 ;;
    esac
  fi
  # Hold the lock so a running snapshot cannot write an entry back between
  # its jq and its mv.
  lock_state
  for g in "${files[@]}"; do
    rm -f "$g"
    # Claude is still running while this hook runs. Leave a marker with its
    # pid, so a snapshot in that gap does not record the session again.
    [ -n "$cpid" ] && mkdir -p "$STATE_DIR/ended" && echo "$cpid" > "$STATE_DIR/ended/$(basename "$g" .json)"
    echo "$(date -Is) ended $(basename "$g" .json) reason=$reason" >> "$STATE_DIR/events.log"
  done
}

# Record every live interactive Claude session, or only those inside UNIT.
capture() {
  local want=${1:-} f pid sid cwd kind name n=0
  for f in "$CLAUDE_SESSIONS"/*.json; do
    pid=$(basename "$f" .json)
    [ -d "/proc/$pid" ] || continue
    kind=$(jq -r '.kind // empty' "$f"); [ "$kind" = "interactive" ] || continue
    started_in_terminal "$pid" || continue
    [ -z "$want" ] || [ "$(unit_of "$pid")" = "$want" ] || continue
    sid=$(jq -r '.sessionId // empty' "$f"); cwd=$(jq -r '.cwd // empty' "$f")
    name=$(jq -r '.name // empty' "$f")
    [ -n "$sid" ] && [ -n "$cwd" ] || continue
    RECORDED=; record "$pid" "$sid" "$cwd" "$name"
    # plan restores oldest first; date the entry by when the session started
    local started_ms; started_ms=$(jq -r '.startedAt // empty' "$f")
    # record may file the entry under the transcript's project folder, not this
    # cwd; touch the file it wrote, and never create one (-c): a touch on the
    # cwd path left empty entries behind (2026-11-23 to 11-25).
    [ -n "$started_ms" ] && [ -n "$RECORDED" ] && touch -c -d "@$((started_ms / 1000))" "$RECORDED"
    n=$((n + 1)); echo "recorded $sid ${name:+($name) }$cwd"
  done
  echo "$n session(s) recorded"
}

# Serialize snapshot and hook_end on the entries. The lock lasts until the
# process exits. After 6 s go on anyway: the hook has 10 s in all, and a late
# write is better than none.
lock_state() {
  mkdir -p "$STATE_DIR"
  exec 9> "$STATE_DIR/.lock"
  flock -w 6 9 || true
}

# Which mux server is running: <boot id>:<pid>, or nothing. The pid alone is
# not enough: the server starts early at boot with a low pid (1213 on
# 2026-10-07) that the next boot can hand out again. Then plan would take the
# new server for the old one and skip both the saved order and the stamp check.
mux_pid() {
  # tests set CLAUDE_PERSIST_MUX_ID (empty means no server is running)
  if [ -n "${CLAUDE_PERSIST_MUX_ID+x}" ]; then
    [ -n "$CLAUDE_PERSIST_MUX_ID" ] && printf '%s\n' "$CLAUDE_PERSIST_MUX_ID"
    return 0
  fi
  local p; p=$(systemctl --user show -p MainPID --value "$MUX_UNIT" 2>/dev/null)
  [ -n "$p" ] && [ "$p" != 0 ] || return 0
  printf '%s:%s\n' "$(cat /proc/sys/kernel/random/boot_id)" "$p"
}

# The FrankenTerm CLI, talking to the mux server's own socket, not a GUI's (a GUI
# numbers panes its own way). The CLI falls back to WEZTERM_UNIX_SOCKET, so clear
# that one too.
ft() { env -u FRANKENTERM_UNIX_SOCKET -u WEZTERM_UNIX_SOCKET -u WEZTERM_PANE "$FT_CLI" cli "$@"; }

# Is this session id running in any live Claude process? A session that Claude
# handed to its background daemon lives on under another pid (kind "bg").
session_running() {
  local sf
  for sf in $(grep -l -F -- "\"$1\"" "$CLAUDE_SESSIONS"/*.json 2>/dev/null); do
    claude_alive "$(basename "$sf" .json)" "$1" && return 0
  done
  return 1
}

# Open a tab in the mux server that runs CMD in CWD, then keeps a fish shell open,
# and print the new pane id. `cli spawn` hands the caller's environment to the new
# tab. Clear what belongs to the caller's own Claude session: with aiolos-rc's
# preload and shim port, the resumed session's shim would send its own requests
# into the caller's shim and fail; with ANTHROPIC_BASE_URL=api.anthropic.com,
# aiolos-rc would send inference straight to Anthropic. The timer runs with
# systemd's short PATH, so give the tab the PATH of a login shell.
spawn_tab() {
  local window_id=$1 cwd=$2 cmd=$3 lp listing
  local -a where=(--new-window)
  # Without a window id, ask the server again. Open a new window only when the
  # server really has none; if it cannot be asked, fail rather than split tabs
  # into a window the user did not ask for.
  if [ -z "$window_id" ]; then
    listing=$(ft list --json 2>/dev/null) || { echo "spawn_tab: cannot list mux windows, not spawning" >&2; return 1; }
    window_id=$(jq -r '.[0].window_id // empty' <<<"$listing") \
      || { echo "spawn_tab: unreadable mux listing, not spawning" >&2; return 1; }
  fi
  [ -n "$window_id" ] && where=(--window-id "$window_id")
  lp=$(fish -lc 'string join : $PATH' 2>/dev/null)
  [ -n "$lp" ] && cmd="export PATH=$(printf '%q' "$lp"); $cmd"
  env -u LD_PRELOAD -u AIOLOS_RC_PORT -u AIOLOS_RC_SCOPED -u CLAUDECODE \
      -u CLAUDE_CODE_ENTRYPOINT -u ANTHROPIC_BASE_URL \
      -u FRANKENTERM_UNIX_SOCKET -u WEZTERM_UNIX_SOCKET -u WEZTERM_PANE \
    "$FT_CLI" cli spawn "${where[@]}" --cwd "$cwd" -- bash -c "$cmd; exec fish -l"
}

# The opencode session a running opencode process (pid $1, folder $2) is in:
# its -s/--session argument, else the newest top-level session in that folder
# updated since the process started. The database is opened read-only. Prints
# nothing when no session is found (a fresh opencode that has no message yet).
opencode_session() {
  local pid=$1 cwd=$2 i a start_ms id dir want
  local -a argv
  mapfile -d '' -t argv < "/proc/$pid/cmdline" 2>/dev/null
  for ((i = 1; i < ${#argv[@]}; i++)); do
    a=${argv[$i]}
    case "$a" in
      -s|--session) printf '%s\n' "${argv[$((i + 1))]:-}"; return 0 ;;
      --session=*) printf '%s\n' "${a#--session=}"; return 0 ;;
    esac
  done
  [ -f "$OPENCODE_DB" ] && command -v sqlite3 >/dev/null || return 0
  # process start time in ms since the epoch: field 22 of stat, in clock ticks
  start_ms=$(awk -v bt="$BOOT_TIME" -v hz="$(getconf CLK_TCK)" \
    '{ sub(/^.*\) /, ""); printf "%d", (bt + $20 / hz) * 1000 }' "/proc/$pid/stat" 2>/dev/null)
  [ -n "$start_ms" ] || start_ms=0
  want=$(realpath -m -- "$cwd")
  while IFS=$'\t' read -r id dir; do
    # the folder may be stored through a symlink (~/work/x for ~/projects/x)
    [ "$(realpath -m -- "$dir")" = "$want" ] && { printf '%s\n' "$id"; return 0; }
  done < <(sqlite3 -readonly -separator $'\t' "$OPENCODE_DB" \
    "select id, directory from session where parent_id is null and time_archived is null
       and time_updated >= $start_ms order by time_updated desc limit 50" 2>/dev/null)
}

# Print one row per pane of the mux listing $1 (`cli list --json`), in its order:
# <window> TAB <pane> TAB <kind> TAB <cwd> TAB <arg>. kind is claude (arg: the
# session id), opencode (arg: its session id, or empty), shell, or other (arg:
# the program's name; it is not restarted, the tab comes back as a shell).
# Classify by the processes in the pane's foreground process group.
pane_rows() {
  local listing=$1 pid pgid tpgid tt w p tty lcwd q kind arg cwd lead comm sid cpid
  local -A fg_of=() all_of=()
  while read -r pid pgid tpgid tt; do
    [ "$tt" = "?" ] && continue
    all_of[$tt]+="$pid "
    [ "$pgid" = "$tpgid" ] && fg_of[$tt]+="$pid "
  done < <(ps -e -o pid=,pgid=,tpgid=,tty= 2>/dev/null)
  while IFS=$'\t' read -r w p tty lcwd; do
    tty=${tty#/dev/}
    # the listing's cwd is a file:// URL; prefer the process's own cwd below
    if [ -n "$lcwd" ]; then
      lcwd=${lcwd#file://}; [ "${lcwd:0:1}" = / ] || lcwd=/${lcwd#*/}
      [ "$lcwd" = / ] || lcwd=${lcwd%/}
    fi
    kind="" arg="" cwd="" lead="" cpid=""
    local procs=${fg_of[$tty]:-${all_of[$tty]:-}}
    for q in $procs; do
      [ -n "$lead" ] || lead=$q
      [ "$(awk '{print $5}' "/proc/$q/stat" 2>/dev/null)" = "$q" ] && lead=$q
      if [ -f "$CLAUDE_SESSIONS/$q.json" ]; then
        sid=$(jq -r '.sessionId // empty' "$CLAUDE_SESSIONS/$q.json" 2>/dev/null)
      else
        sid=$(claude_cmdline_sid "$q")
      fi
      if [ -n "$sid" ] && claude_alive "$q" "$sid"; then
        kind=claude arg=$sid cpid=$q cwd=$(readlink "/proc/$q/cwd" 2>/dev/null); break
      fi
      local -a av=()
      mapfile -d '' -t av < "/proc/$q/cmdline" 2>/dev/null
      # the opencode binary itself, or node running its script
      if [ "${av[0]:-}" != "" ] && [ "${av[0]##*/}" = opencode ] \
         || { [ "${av[1]:-}" != "" ] && [ "${av[1]##*/}" = opencode ]; }; then
        cwd=$(readlink "/proc/$q/cwd" 2>/dev/null)
        kind=opencode arg=$(opencode_session "$q" "${cwd:-$lcwd}"); break
      fi
    done
    if [ -z "$kind" ]; then
      comm=$(cat "/proc/${lead:-0}/comm" 2>/dev/null)
      case "$comm" in
        ""|fish|bash|zsh|sh|dash) kind=shell ;;
        *) kind=other arg=$comm ;;
      esac
      [ -n "$lead" ] && cwd=$(readlink "/proc/$lead/cwd" 2>/dev/null)
    fi
    # never an empty cwd: plan splits on tabs, and empty fields would collapse
    # the 6th column is the Claude pid (snapshot records entries from it)
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$w" "$p" "$kind" "${cwd:-${lcwd:-?}}" "$arg" "$cpid"
  done < <(jq -r '.[] | [.window_id, .pane_id, (.tty_name // ""), (.cwd // "")] | @tsv' <<<"$listing" 2>/dev/null)
}

# The place (0-based) that the pane $2 of the old server $1 had in that
# server's tab order, from panes.used (the panes file plan used, in tab order).
# Falls back to the row of Claude session $3. Prints 1000000 when unknown, so
# the tab goes after every tab whose place is known.
old_slot() {
  local mux=$1 pane=$2 sid=$3 s=""
  if [ "$(head -1 "$PANES.used" 2>/dev/null)" = "mux $mux" ]; then
    s=$(awk -F'\t' -v p="$pane" -v sid="$sid" '
      NR == 1 { next }
      p != "" && $2 == p { print NR - 2; found = 1; exit }
      $3 == "claude" && $5 == sid && bysid == "" { bysid = NR - 2 }
      END { if (!found && bysid != "") print bysid }' "$PANES.used")
  fi
  printf '%s\n' "${s:-1000000}"
}

# Match the panes of this server (pane_rows output on stdin) to the rows of the
# old server's panes file $1, and print "<pane> TAB <old place>" for each match.
# Claude and opencode panes match by session id; a shell matches the first
# unclaimed old row in the same folder that came back as a shell (a shell, an
# other program, or a Claude with no entry), and a fresh opencode an old
# opencode row in the same folder with no session id.
pane_slots() {
  awk -F'\t' '
    FILENAME == ARGV[1] { if (FNR == 1) next; i = FNR - 2; ok[i] = $3; oc[i] = $4; oa[i] = $5; n = i + 1; next }
    { m++; cp[m] = $2; ck[m] = $3; cc[m] = $4; ca[m] = $5 }
    END {
      for (j = 1; j <= m; j++) if ((ck[j] == "claude" || ck[j] == "opencode") && ca[j] != "")
        for (i = 0; i < n; i++) if (!(i in used) && ok[i] == ck[j] && oa[i] == ca[j]) { used[i] = 1; got[j] = i; break }
      for (pass = 1; pass <= 2; pass++)
        for (j = 1; j <= m; j++) {
          if (j in got) continue
          for (i = 0; i < n; i++) {
            if ((i in used) || oc[i] != cc[j]) continue
            if (ck[j] == "shell" || ck[j] == "other") {
              if (pass == 1 && ok[i] != "shell" && ok[i] != "other") continue
              if (pass == 2 && ok[i] != "claude") continue
            } else if (ck[j] == "opencode") {
              if (pass == 2 || ok[i] != "opencode" || oa[i] != "") continue
            } else continue
            used[i] = 1; got[j] = i; break
          }
        }
      for (j = 1; j <= m; j++) if (j in got) print cp[j] "\t" got[j]
    }' "$1" -
}

# Where a tab with old place $1 belongs, given the mux listing (`cli list
# --json`) on stdin and the name $2 of an array mapping pane id to old place.
# Prints "<window id> TAB <tab index>": right after the last tab whose old place
# is lower, else at the first tab whose old place is higher. With no known
# neighbour it prints the first window and an empty index (leave it at the end).
tab_target() {
  local want=$1 p
  local -n slots_=$2
  awk -F'\t' -v want="$want" '
    FILENAME == ARGV[1] { slot[$1] = $2; next }
    {
      w = $1; t = $2; p = $3; k = w SUBSEP t
      if (!(k in idx)) { idx[k] = cnt[w]++; m++; key[m] = k; win[m] = w; if (first == "") first = w }
      if ((p in slot) && (!(k in ts) || slot[p] + 0 < ts[k])) ts[k] = slot[p] + 0
    }
    END {
      pw = ""
      for (j = 1; j <= m; j++) if ((key[j] in ts) && ts[key[j]] < want + 0) { pw = win[j]; pi = idx[key[j]] }
      if (pw != "") { print pw "\t" pi + 1; exit }
      for (j = 1; j <= m; j++) if ((key[j] in ts) && ts[key[j]] > want + 0) { print win[j] "\t" idx[key[j]]; exit }
      print first "\t"
    }' <(for p in "${!slots_[@]}"; do printf '%s\t%s\n' "$p" "${slots_[$p]}"; done) \
       <(jq -r '.[] | [.window_id, .tab_id, .pane_id] | @tsv' 2>/dev/null)
}

# Does a terminal (of the mux or of herdr-core) run a Claude? Looks at the program file, the tty
# and the terminal's variables, not at Claude's session files: those can be what is unreadable.
terminal_runs_claude() {
  local p
  for p in /proc/[0-9]*; do
    [[ "$(readlink "$p/exe" 2>/dev/null)" == */claude/versions/* ]] || continue
    awk '{ sub(/^.*\) /, ""); exit !$5 }' "$p/stat" 2>/dev/null || continue   # field 5: the tty
    tr '\0' '\n' < "$p/environ" 2>/dev/null | awk '
      /^(WEZTERM_PANE|HC_TERMINAL_ID)=./ { t = 1 } /^CLAUDE_PERSIST=0$/ { off = 1 } END { exit !(t && !off) }' && return 0
  done
  return 1
}

# Save the mux server's tab order: a header line with the server's id, then
# <window id> TAB <pane id> per pane, in tab order. Ask the server's own socket,
# not a GUI's (a GUI numbers panes its own way). Keep the old file when the
# server answers with nothing, so a dying server cannot wipe it.
snapshot() {
  local pid listing rows
  pid=$(mux_pid); [ -n "$pid" ] || return 0
  listing=$(ft list --json 2>/dev/null)
  rows=$(jq -r '.[] | "\(.window_id)\t\(.pane_id)"' <<<"$listing" 2>/dev/null)
  [ -n "$rows" ] || return 0
  lock_state
  { echo "mux $pid"; printf '%s\n' "$rows"; } > "$TAB_ORDER.tmp" && mv "$TAB_ORDER.tmp" "$TAB_ORDER"
  # What runs in each pane, so plan can bring back shell and opencode tabs too.
  local prow
  prow=$(pane_rows "$listing")
  [ -n "$prow" ] && { echo "mux $pid"; printf '%s\n' "$prow"; } > "$PANES.tmp" && mv "$PANES.tmp" "$PANES"

  local f epid pane sf ssid scwd em
  # Every Claude running in a pane must have an entry that names its pid,
  # however it was started. The loop below finds Claude through
  # ~/.claude/sessions/<pid>.json, which some Claude versions do not write,
  # and then the SessionStart hook cannot find its Claude either.
  local cw_ cp_ ck_ cc_ cs_ cpid_ g_ have_
  while IFS=$'\t' read -r cw_ cp_ ck_ cc_ cs_ cpid_; do
    [ "$ck_" = claude ] && [ -n "$cs_" ] && [ -n "${cpid_:-}" ] || continue
    tr '\0' '\n' < "/proc/$cpid_/environ" 2>/dev/null | grep -qx 'CLAUDE_PERSIST=0' && continue
    have_=""
    for g_ in "$SESS_DIR/$cs_"@*.json; do
      [ -e "$g_" ] && [ "$(jq -r '.pid // 0' "$g_" 2>/dev/null)" = "$cpid_" ] && have_=1
    done
    [ -n "$have_" ] && continue
    em="$STATE_DIR/ended/$(basename "$(entry_file "$cs_" "$cc_")" .json)"
    [ "$(cat "$em" 2>/dev/null)" = "$cpid_" ] && continue
    record "$cpid_" "$cs_" "$cc_" ""
    echo "$(date -Is) recorded $cs_ ($cc_) from snapshot: Claude pid $cpid_ in pane $cp_ had no entry with its pid" >> "$STATE_DIR/events.log"
  done <<<"$prow"
  local -A row_pane=() row_tty=()
  local w_ p_ t_
  while IFS=$'\t' read -r w_ p_; do row_pane[$p_]=1; done <<<"$rows"
  # The terminal of each pane. Pane ids start over in every mux server, so a
  # Claude that outlived the last server can have the pane id of a new pane.
  # A tty cannot be shared: the old Claude still holds its pts open, so the new
  # server gets other numbers. "Is this Claude in this server" asks by tty.
  while IFS= read -r t_; do [ -n "$t_" ] && row_tty[$t_]=1; done \
    < <(jq -r '.[].tty_name // empty' <<<"$listing" 2>/dev/null)
  in_this_mux() { local t; t=$(readlink "/proc/$1/fd/0" 2>/dev/null); [ -n "$t" ] && [ -n "${row_tty[$t]:-}" ]; }

  # Record live terminal sessions in this server that have no entry. Their
  # SessionStart hook can miss: at boot about 40 sessions start at once, and
  # the hook has 10 s. A session missing here would not come back.
  for sf in "$CLAUDE_SESSIONS"/*.json; do
    [ -e "$sf" ] || continue
    epid=$(basename "$sf" .json)
    [ -d "/proc/$epid" ] || continue
    [ "$(jq -r '.kind // empty' "$sf" 2>/dev/null)" = interactive ] || continue
    started_in_terminal "$epid" || continue
    pane=$(tr '\0' '\n' < "/proc/$epid/environ" 2>/dev/null | sed -n 's/^WEZTERM_PANE=//p' | head -1)
    [ -n "$pane" ] && in_this_mux "$epid" || continue
    tr '\0' '\n' < "/proc/$epid/environ" 2>/dev/null | grep -qx 'CLAUDE_PERSIST=0' && continue
    ssid=$(jq -r '.sessionId // empty' "$sf"); scwd=$(jq -r '.cwd // empty' "$sf")
    [ -n "$ssid" ] && [ -n "$scwd" ] || continue
    [ -f "$(entry_file "$ssid" "$scwd")" ] && continue
    em="$STATE_DIR/ended/$(basename "$(entry_file "$ssid" "$scwd")" .json)"
    [ "$(cat "$em" 2>/dev/null)" = "$epid" ] && continue
    record "$epid" "$ssid" "$scwd" "$(jq -r '.name // empty' "$sf")"
    echo "$(date -Is) recorded $ssid ($scwd) from snapshot: pane $pane had no entry" >> "$STATE_DIR/events.log"
  done

  # Fill in the pane of entries recorded without one (older entries, and
  # sessions Claude keeps no ~/.claude/sessions file for, which capture misses).
  for f in "$SESS_DIR"/*.json; do
    [ -e "$f" ] || continue
    [ "$(jq -r '.pane // empty' "$f")" = "" ] || continue
    epid=$(jq -r '.pid // 0' "$f")
    [ "$epid" -gt 0 ] && [ -r "/proc/$epid/environ" ] || continue
    grep -qaF -- "$(jq -r .session_id "$f")" "/proc/$epid/cmdline" 2>/dev/null \
      || [ -f "$CLAUDE_SESSIONS/$epid.json" ] || continue
    pane=$(tr '\0' '\n' < "/proc/$epid/environ" | sed -n 's/^WEZTERM_PANE=//p' | head -1)
    [ -n "$pane" ] || continue
    jq --argjson pane "$pane" '.pane = $pane' "$f" > "$f.tmp" && touch -r "$f" "$f.tmp" && mv "$f.tmp" "$f"
  done

  # Mark live sessions that run in herdr-core, and keep their hc terminal,
  # space and tab current. restore-hc resumes these.
  local hinfo
  for f in "$SESS_DIR"/*.json; do
    [ -e "$f" ] || continue
    epid=$(jq -r '.pid // 0' "$f")
    claude_alive "$epid" "$(jq -r .session_id "$f")" || continue
    # A failed lookup must not overwrite the saved terminal (see hc_info).
    hinfo=$(hc_info "$epid") || continue
    if [ -n "$hinfo" ] && [ "$(jq -c '.hc // empty' "$f")" != "$hinfo" ]; then
      jq --argjson h "$hinfo" '.hc = $h | .pane = null' "$f" > "$f.tmp" && touch -r "$f" "$f.tmp" && mv "$f.tmp" "$f"
    fi
  done

  # Stamp each live session with this server's id. plan resumes only the
  # sessions stamped by the server that just went away, which are the ones
  # still open at its last snapshot (at most 30 s before it stopped). An entry
  # whose tab was closed without a SessionEnd hook keeps an old stamp and is
  # dropped instead of coming back. Only a session whose terminal is in this
  # server gets the stamp: a Claude that outlived the last server keeps that
  # server's stamp, so its exit hook keeps the entry and the late resume below
  # brings it back.
  for f in "$SESS_DIR"/*.json; do
    [ -e "$f" ] || continue
    epid=$(jq -r '.pid // 0' "$f")
    claude_alive "$epid" "$(jq -r .session_id "$f")" || continue
    [ "$(jq -r '.mux // empty' "$f")" = "$pid" ] && continue
    in_this_mux "$epid" || continue
    jq --arg m "$pid" '.mux = $m' "$f" > "$f.tmp" && touch -r "$f" "$f.tmp" && mv "$f.tmp" "$f"
  done

  # Is the machine or this server going down? Then sessions and panes are
  # going away: nothing is retired below, and the live list only grows.
  local stopping=""
  [ "$(systemctl is-system-running 2>/dev/null)" = stopping ] && stopping=1
  [ "$(systemctl --user is-active "$MUX_UNIT" 2>/dev/null)" = active ] || stopping=1

  # Save the session ids whose Claude is running now, whatever their stamp.
  # plan resumes these even when the stamp is old: a session that was running
  # at the last snapshot must come back. The stamp alone missed sessions whose
  # terminal was not matched to this server.
  local lsid_ lrows=""
  for f in "$SESS_DIR"/*.json; do
    [ -e "$f" ] || continue
    lsid_=$(jq -r '.session_id // empty' "$f" 2>/dev/null)
    [ -n "$lsid_" ] && claude_alive "$(jq -r '.pid // 0' "$f")" "$lsid_" && lrows+="$lsid_"$'\n'
  done
  # While the machine or the server is stopping, Claude processes are dying one
  # by one: keep the ids the earlier snapshot of this server saw as well.
  if [ -n "$stopping" ] && [ "$(head -1 "$LIVE" 2>/dev/null)" = "mux $pid" ]; then
    lrows+=$(tail -n +2 "$LIVE")$'\n'
  fi
  # No session recognised while terminals run a Claude is a fault, not an empty desk: restore-hc
  # would drop every session after a reboot. Keep the old list.
  if [ -z "${lrows//$'\n'/}" ] && terminal_runs_claude; then
    LIST_KEPT=1
    echo "claude-persist: terminals run a Claude, but no session was recognised: the old list is kept" >&2
  else
    { echo "mux $pid"; printf '%s' "$lrows" | sed '/^$/d' | sort -u; } > "$LIVE.tmp" && mv "$LIVE.tmp" "$LIVE"
  fi

  # Retire the entries of closed tabs: stamped by this server, Claude no longer
  # running, and the pane gone from this server's list. Closing a tab can kill
  # Claude before its SessionEnd hook runs, and those entries used to come back
  # at the next boot. Pane ids are never reused within one server, and a tab
  # whose Claude exited still has its pane (the fish shell after it).
  # Never during shutdown: sessions and panes are going away then, and their
  # entries must stay for the next boot.
  mkdir -p "$STATE_DIR/restored"
  for f in "$SESS_DIR"/*.json; do
    [ -z "$stopping" ] || break
    [ -e "$f" ] || continue
    [ "$(jq -r '.mux // empty' "$f")" = "$pid" ] || continue
    pane=$(jq -r '.pane // empty' "$f"); [ -n "$pane" ] || continue
    [ -n "${row_pane[$pane]:-}" ] && continue
    claude_alive "$(jq -r '.pid // 0' "$f")" "$(jq -r .session_id "$f")" && continue
    mv "$f" "$STATE_DIR/restored/"
    echo "$(date -Is) closed $(basename "$f" .json): pane $pane is gone from mux $pid" >> "$STATE_DIR/events.log"
  done
  # Resume sessions whose Claude outlived its mux server. At mux startup plan
  # skips a session that is still running and marks it late. Its Claude dies
  # soon after (its terminal is gone), its exit hook keeps the entry because the
  # stamp is the old server's, and nothing else would bring it back. On
  # 2026-10-12 kpp had to be resumed by hand. A session that Claude moved to its
  # background daemon is still running under another pid: drop that entry.
  #
  # Each one goes back to its place in the old server's tab order, not to the
  # end of the window. On 2026-11-05 the mux server crashed 7 minutes after a
  # reboot, 22 sessions came back late, and they were appended in the order of
  # their session ids, which scrambled the tabs.
  local late lsid lcmd lpane lslot lw lidx ltab lrow lf
  local -a late_rows=()
  for f in "$SESS_DIR"/*.json; do
    [ -z "$stopping" ] || break
    [ -e "$f" ] || continue
    late=$(jq -r '.late // empty' "$f"); [ -n "$late" ] || continue
    runs_elsewhere "$f" && continue
    lsid=$(jq -r .session_id "$f")
    claude_alive "$(jq -r '.pid // 0' "$f")" "$lsid" && continue
    if [ "$(jq -r '.mux // empty' "$f")" != "$late" ] || session_running "$lsid"; then
      mv "$f" "$STATE_DIR/restored/"
      echo "$(date -Is) late $(basename "$f" .json): not resumed, restamped or still running elsewhere" >> "$STATE_DIR/events.log"
      continue
    fi
    late_rows+=("$(old_slot "$late" "$(jq -r '.pane // empty' "$f")" "$lsid")"$'\t'"$f")
  done
  if [ ${#late_rows[@]} -gt 0 ]; then
    # The old tab order, and where the tabs of this server sit in it.
    local -A slot_of=()
    local sp_ ss_
    if [ -f "$PANES.used" ]; then
      while IFS=$'\t' read -r sp_ ss_; do slot_of[$sp_]=$ss_; done \
        < <(pane_slots "$PANES.used" <<<"$prow")
    fi
    while IFS= read -r lrow; do
      lslot=${lrow%%$'\t'*}; lf=${lrow#*$'\t'}
      late=$(jq -r '.late // empty' "$lf")
      lcmd=$(resume_cmd "$lf") || { mv "$lf" "$STATE_DIR/restored/"; continue; }
      # The window and position to put it in: after the tab that came before it
      # in the old order, else before the one that came after it.
      lw="" lidx=""
      IFS=$'\t' read -r lw lidx < <(ft list --json 2>/dev/null | tab_target "$lslot" slot_of)
      mv "$lf" "$STATE_DIR/restored/"
      lf="$STATE_DIR/restored/$(basename "$lf")"
      if lpane=$(spawn_tab "$lw" "$(jq -r .cwd "$lf")" "$lcmd"); then
        slot_of[$lpane]=$lslot
        if [ -n "$lidx" ]; then
          ltab=$(ft list --json 2>/dev/null | jq -r --argjson p "$lpane" '.[] | select(.pane_id == $p) | .tab_id' | head -1)
          [ -n "$ltab" ] && ft move-tab --tab-id "$ltab" --index "$lidx" >/dev/null 2>&1 || lidx="end (move failed)"
        fi
        echo "$(date -Is) late $(basename "$lf" .json): resumed in pane $lpane at tab ${lidx:-end} (old place $lslot), its Claude outlived mux $late" >> "$STATE_DIR/events.log"
      else
        echo "$(date -Is) late $(basename "$lf" .json): spawn failed" >> "$STATE_DIR/events.log"
      fi
    done < <(printf '%s\n' "${late_rows[@]}" | sort -s -t$'\t' -k1,1n)
  fi

  # Drop ended markers once their Claude process is gone.
  for em in "$STATE_DIR"/ended/*; do
    [ -e "$em" ] || continue
    [ -d "/proc/$(cat "$em" 2>/dev/null)" ] || rm -f "$em"
  done

  # Save each live session's status (busy, waiting or idle) so the restore
  # knows which sessions were cut off mid-turn. Claude deletes its
  # ~/.claude/sessions/<pid>.json file on exit, so it has to be copied now.
  local status
  for f in "$SESS_DIR"/*.json; do
    [ -e "$f" ] || continue
    epid=$(jq -r '.pid // 0' "$f")
    [ -f "$CLAUDE_SESSIONS/$epid.json" ] || continue
    status=$(jq -r '.status // empty' "$CLAUDE_SESSIONS/$epid.json" 2>/dev/null)
    [ -n "$status" ] || continue
    [ "$(jq -r '.status // empty' "$f")" = "$status" ] && continue
    jq --arg s "$status" '.status = $s' "$f" > "$f.tmp" && touch -r "$f" "$f.tmp" && mv "$f.tmp" "$f"
  done
}

# Print the prompt to start a resumed session with, or nothing. A restart
# loses what lives only in the Claude process: a /goal (a session-scoped Stop
# hook), a /loop's pending ScheduleWakeup, an open question, and the turn that
# was running. Idle sessions get no prompt, so they stay quiet.
resume_prompt() {
  local transcript=$1 status=$2
  python3 "$(dirname "${BASH_SOURCE[0]}")/claude-persist-resume.py" "$transcript" "$status" 2>/dev/null
}

# Print what plan works through, in the order to resume it: by the pane's
# place in the saved tab order, then the rest of the entries oldest first.
# One line per item: "entry TAB <file>", or, when a panes file $1 is given,
# "pane TAB <kind> TAB <pane> TAB <cwd> TAB <arg>" for each pane in it. At the
# same place an entry comes before its pane. The saved order is used only when
# it came from an earlier mux server: pane ids start over in a new server, so a
# snapshot of the current one says nothing about the recorded panes.
ordered_entries() {
  local panes_file=${1:-}
  local -A pos=()
  local tag spid w p i=0 n=0 f pane k pc pa
  if [ -f "$TAB_ORDER" ]; then
    read -r tag spid < "$TAB_ORDER"
    if [ "$tag" = mux ] && [ "$spid" != "$(mux_pid)" ]; then
      while IFS=$'\t' read -r w p; do
        [ -n "${pos[$p]:-}" ] || pos[$p]=$i; i=$((i + 1))
      done < <(tail -n +2 "$TAB_ORDER")
    fi
  fi
  {
    while IFS= read -r f; do
      pane=$(jq -r '.pane // empty' "$f" 2>/dev/null)
      printf '%d\t0\tentry\t%s\n' "${pos[${pane:-x}]:-$((1000000 + n))}" "$f"
      n=$((n + 1))
    done < <(ls -1tr "$SESS_DIR"/*.json 2>/dev/null)
    if [ -n "$panes_file" ] && [ -f "$panes_file" ]; then
      i=0
      while IFS=$'\t' read -r w p k pc pa _; do
        [ -n "$p" ] || continue
        printf '%d\t1\tpane\t%s\t%s\t%s\t%s\n' "${pos[$p]:-$((2000000 + i))}" "$k" "$p" "$pc" "$pa"
        i=$((i + 1))
      done < <(tail -n +2 "$panes_file")
    fi
  } | sort -s -t$'\t' -k1,1n -k2,2n | cut -f3-
}

# The folder $1 after the 2026-10 move between ~/work and ~/projects, when $1
# is gone and the other one exists.
relocated_dir() {
  local d=$1 alt=""
  case "$d/" in
    "$HOME/work/"*) alt="$HOME/projects${d#"$HOME/work"}" ;;
    "$HOME/projects/"*) alt="$HOME/work${d#"$HOME/projects"}" ;;
  esac
  [ -n "$alt" ] && [ -d "$alt" ] && printf '%s\n' "$alt"
}

# The tab title for a session: the last name given with /rename, which Claude
# stores in the transcript, else the last title Claude generated, else the
# folder name. The name recorded at
# SessionStart is no good: it is often Claude's generated name with a short
# hex suffix (manager-ci-bd), from before the session was renamed.
tab_title() {
  local transcript=$1 cwd=$2 t=""
  if [ -f "$transcript" ]; then
    t=$(grep -a -F '"type":"custom-title"' "$transcript" | tail -1 | jq -r '.customTitle // empty' 2>/dev/null)
    # else the title Claude generated, which the live tab shows
    [ -n "$t" ] || t=$(grep -a -F '"type":"ai-title"' "$transcript" | tail -1 | jq -r '.aiTitle // empty' 2>/dev/null)
  fi
  printf '%s' "${t:-$(basename "$cwd")}"
}

# Print the bash command that resumes the session of entry file $1, run through
# claude-tab-run when it is installed.
resume_cmd() {
  local inner
  inner=$(resume_cmd_inner "$1") || return 1
  if [ -x "$TAB_RUN" ]; then
    printf '%q %q\n' "$TAB_RUN" "$inner"
  else
    printf '%s\n' "$inner"
  fi
}

# Print the bash command that resumes the session of entry file $1.
resume_cmd_inner() {
  local f=$1 a prompt cmd
  cmd="cd $(printf '%q' "$(jq -r .cwd "$f")") &&"
  if [ "$(jq '.launcher | length' "$f")" -gt 0 ]; then
    while IFS= read -r a; do cmd+=" $(printf '%q' "$a")"; done < <(jq -r '.launcher[]' "$f")
  elif [ -x "$AIOLOS_RC" ]; then
    # No saved launcher: the session was started with plain `claude`. Resume it
    # through aiolos-rc anyway (routed like `c`), so it runs in its own scope in
    # claude.slice instead of the mux's cgroup in app.slice. On 2026-10-30
    # manager-machine had been resumed bare since 10-19 and sat in app.slice.
    cmd+=" CLAUDE_BIN=$(printf '%q' "$CLAUDE_BIN") $(printf '%q' "$AIOLOS_RC") --no-pin"
  else
    cmd+=" $(printf '%q' "$CLAUDE_BIN")"
    # aiolos-rc adds the Agent Hub channel flag by itself; the bare binary
    # needs it here. --resume follows, which ends the flag's list of values.
    if [ -x "$CHANNEL_ARGS" ]; then
      while IFS= read -r a; do cmd+=" $(printf '%q' "$a")"; done < <("$CHANNEL_ARGS")
    fi
  fi
  cmd+=" --resume $(printf '%q' "$(jq -r .session_id "$f")")"
  while IFS= read -r a; do cmd+=" $(printf '%q' "$a")"; done < <(jq -r '.flags[]' "$f")
  # `--` ends the options, so a variadic flag such as --add-dir cannot take the prompt
  prompt=$(resume_prompt "$(jq -r '.transcript // empty' "$f")" "$(jq -r '.status // empty' "$f")")
  [ -n "$prompt" ] && cmd+=" -- $(printf '%q' "$prompt")"
  printf '%s\n' "$cmd"
}

# Mark a folder as trusted in ~/.claude.json, so a resumed session does not
# stop at "Do you trust the files in this folder?". Claude keys trust by path,
# so a folder that moved has none: on 2026-10-30 retire-work-symlinks moved
# ~/work/aiolos, job-system and life to ~/projects, and all three resumed tabs
# waited at the prompt. Every resumed folder ran a session before, so it was
# trusted once already. Inside a git repo Claude looks no higher than the repo
# root, so mark the root too. Claude writes the file by temp file and rename,
# with no lock; plan runs at boot before any Claude starts.
CLAUDE_CONFIG="${CLAUDE_PERSIST_CONFIG:-$HOME/.claude.json}"
trust_folder() {
  local dir=$1 log=$2 root key tmp
  [ -f "$CLAUDE_CONFIG" ] || return 0
  root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)
  for key in "$dir" ${root:+"$root"}; do
    [ "$(jq -r --arg k "$key" '.projects[$k].hasTrustDialogAccepted // false' "$CLAUDE_CONFIG")" = true ] && continue
    tmp="$CLAUDE_CONFIG.tmp.persist.$$"
    jq --arg k "$key" '.projects[$k] = ((.projects[$k] // {}) + {hasTrustDialogAccepted: true})' \
      "$CLAUDE_CONFIG" > "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$CLAUDE_CONFIG" \
      && echo "trust $key: marked trusted for resume" >> "$log"
  done
}

# Print one line per tab to reopen: <cwd> TAB <tab title> TAB <bash command>.
# The command cds into <cwd> itself, because some spawn APIs ignore the cwd
# they are given (Frankenterm's Lua spawn_tab when a command is set, and
# `cli spawn --cwd`). Claude entries are moved to restored/ as they are handed
# out; the resumed session's SessionStart hook writes a fresh entry. After a
# restart of the mux server (not when run by hand against a live one), the
# shell and opencode tabs of the last snapshot come back too.
#
# Every entry and pane gets a line in restore.log saying what was done with it
# and why: resume, reopen, drop, skip or hold. Nothing is left out silently.
plan() {
  mkdir -p "$SESS_DIR" "$STATE_DIR/restored"
  local log="$STATE_DIR/restore.log" f tag spid
  local max=${CLAUDE_PERSIST_MAX:-40} max_panes=${CLAUDE_PERSIST_MAX_PANES:-40}
  local n=0 np=0 last_mux="" panes_file="" k a b c d
  local -A newest=() mt=() live=() seen=() claimed=() resumed_sid=()
  local -a out=()
  # Hold the lock while deciding, so nothing renames or rewrites entries under
  # us. On 2026-10-30 retire-work-symlinks.service moved an entry from
  # ~/work/life to ~/projects/life while plan ran; plan had listed the old name,
  # found it gone, logged "drop : folder  is gone" and never saw the new one.
  lock_state
  # The id of the server that wrote the last snapshot, when that server is
  # gone (the normal case at boot). Run by hand against a live server, the
  # stamp check is skipped and no shell tabs are reopened.
  if [ -f "$TAB_ORDER" ]; then
    read -r tag spid < "$TAB_ORDER"
    [ "$tag" = mux ] && [ "$spid" != "$(mux_pid)" ] && last_mux=$spid
  fi
  echo "=== plan $(date -Is)${last_mux:+ (last mux $last_mux)}" >> "$log"
  # Sessions whose Claude was running at the last snapshot of that server.
  if [ -n "$last_mux" ] && [ "$(head -1 "$LIVE" 2>/dev/null)" = "mux $last_mux" ]; then
    while IFS= read -r a; do [ -n "$a" ] && live[$a]=1; done < <(tail -n +2 "$LIVE")
  fi
  # The panes of that server. Used once: a second plan for the same server
  # (a crash before the first snapshot) must not open the tabs twice.
  if [ -n "$last_mux" ] && [ "$(head -1 "$PANES" 2>/dev/null)" = "mux $last_mux" ]; then
    panes_file="$PANES.used"
    mv "$PANES" "$panes_file"
  fi
  # A pane holds one session at a time. When several entries from the last
  # server claim the same pane, resume only the newest of them.
  local p_ m_ t_
  if [ -n "$last_mux" ]; then
    for f in "$SESS_DIR"/*.json; do
      [ -e "$f" ] || continue
      [ "$(jq -r '.mux // empty' "$f" 2>/dev/null)" = "$last_mux" ] || continue
      p_=$(jq -r '.pane // empty' "$f"); [ -n "$p_" ] || continue
      # Only an entry that can be resumed may claim the pane. A session that
      # starts again in another folder (same pid and pane) writes a second
      # entry whose transcript does not exist; it must not push out the real one.
      t_=$(jq -r '.transcript // empty' "$f")
      { [ -z "$t_" ] || [ -s "$t_" ]; } && [ -d "$(jq -r .cwd "$f")" ] || continue
      m_=$(stat -c %Y "$f")
      if [ -z "${newest[$p_]:-}" ] || [ "$m_" -gt "${mt[$p_]}" ]; then newest[$p_]=$f; mt[$p_]=$m_; fi
    done
  fi

  # One Claude entry.
  plan_entry() {
    local f=$1 key sid cwd transcript pid stamp ep cmd mine=""
    key=$(basename "$f" .json); seen[$key]=1
    if [ ! -f "$f" ]; then
      echo "skip $key: the entry vanished during plan (renamed or removed by another program)" >> "$log"
      # It no longer holds its pane: an entry found under its new name may.
      for p_ in "${!newest[@]}"; do [ "${newest[$p_]}" = "$f" ] && unset "newest[$p_]"; done
      return 0
    fi
    # herdr-core sessions go back there (restore-hc), never into the mux
    if runs_elsewhere "$f"; then
      echo "skip $key: it ran in herdr-core (or the old herdr), restore-hc resumes it" >> "$log"; return 0
    fi
    sid=$(jq -r '.session_id // empty' "$f" 2>/dev/null); cwd=$(jq -r '.cwd // empty' "$f" 2>/dev/null)
    if [ -z "$sid" ] || [ -z "$cwd" ]; then
      echo "drop $key: unreadable entry (no session id or folder)" >> "$log"
      mv "$f" "$STATE_DIR/restored/"; return 0
    fi
    transcript=$(jq -r '.transcript // empty' "$f"); pid=$(jq -r '.pid // 0' "$f")
    stamp=$(jq -r '.mux // empty' "$f")
    [ -n "$last_mux" ] && [ "$stamp" = "$last_mux" ] && mine=1
    p_=$(jq -r '.pane // empty' "$f")
    if claude_alive "$pid" "$sid"; then
      resumed_sid[$sid]=1
      [ -n "$mine" ] && [ -n "$p_" ] && claimed[$p_]="Claude session $sid, still running"
      # It outlived the last server; snapshot resumes it once it exits.
      if [ -n "$mine" ] || { [ -n "${live[$sid]:-}" ] && [ -n "$stamp" ]; }; then
        jq --arg m "$stamp" '.late = $m' "$f" > "$f.tmp" && touch -r "$f" "$f.tmp" && mv "$f.tmp" "$f"
        echo "skip $sid: still running as pid $pid, resumed when it exits" >> "$log"
      else
        echo "skip $sid: still running as pid $pid" >> "$log"
      fi
      return 0
    fi
    if [ -n "$transcript" ] && [ ! -s "$transcript" ]; then
      echo "drop $sid ($cwd): no transcript (session never had a message)" >> "$log"
      mv "$f" "$STATE_DIR/restored/"; return 0
    fi
    if [ ! -d "$cwd" ]; then
      echo "drop $sid: folder $cwd is gone" >> "$log"; mv "$f" "$STATE_DIR/restored/"; return 0
    fi
    if [ -n "$last_mux" ] && [ -z "$mine" ]; then
      if [ -n "${live[$sid]:-}" ]; then
        # A running Claude at the last snapshot wins over an old stamp.
        echo "keep $sid ($cwd): stamped by mux ${stamp:-none}, but its Claude was running at the last snapshot" >> "$log"
      else
        echo "drop $sid ($cwd): not open at the last snapshot of mux $last_mux (stamp ${stamp:-none})" >> "$log"
        mv "$f" "$STATE_DIR/restored/"; return 0
      fi
    fi
    ep=$(transcript_entrypoint "$transcript")
    if [ -n "$ep" ] && [ "$ep" != cli ]; then
      echo "drop $sid ($cwd): started by the Agent SDK ($ep), not in a terminal" >> "$log"
      mv "$f" "$STATE_DIR/restored/"; return 0
    fi
    # Pane ids belong to one server; compare them only among its own entries.
    if [ -n "$mine" ] && [ -n "$p_" ] && [ -n "${newest[$p_]:-}" ] && [ "${newest[$p_]}" != "$f" ]; then
      echo "drop $sid ($cwd): a newer session was in the same pane $p_" >> "$log"
      mv "$f" "$STATE_DIR/restored/"; return 0
    fi
    # Leave the rest on the list, so a runaway list cannot fill memory at boot.
    # Resume them by hand with `claude-persist.sh restore` once you have looked.
    if [ "$n" -ge "$max" ]; then
      [ -n "$mine" ] && [ -n "$p_" ] && claimed[$p_]="Claude session $sid, held over the limit"
      resumed_sid[$sid]=1
      echo "hold $sid ($cwd): over the limit of $max sessions" >> "$log"; return 0
    fi
    n=$((n + 1))
    trust_folder "$cwd" "$log"
    cmd=$(resume_cmd "$f")
    mv "$f" "$STATE_DIR/restored/"
    [ -n "$mine" ] && [ -n "$p_" ] && claimed[$p_]="Claude session $sid"
    resumed_sid[$sid]=1
    echo "resume $sid ($cwd): $cmd" >> "$log"
    out+=("$cwd"$'\t'"$(tab_title "$transcript" "$cwd")"$'\t'"$cmd")
  }

  # One pane of the last server that is not a resumed Claude session.
  plan_pane() {
    local kind=$1 pane=$2 cwd=$3 arg=$4 dir alt cmd what
    if [ -n "${claimed[$pane]:-}" ]; then
      echo "skip pane $pane ($kind): ${claimed[$pane]} is in it" >> "$log"; return 0
    fi
    if [ "$kind" = claude ] && [ -n "${resumed_sid[$arg]:-}" ]; then
      echo "skip pane $pane (claude): its session $arg is handled from its entry" >> "$log"; return 0
    fi
    if [ "$np" -ge "$max_panes" ]; then
      echo "skip pane $pane ($kind, $cwd): over the limit of $max_panes tabs" >> "$log"; return 0
    fi
    dir=$cwd
    if [ ! -d "$dir" ]; then
      if alt=$(relocated_dir "$dir"); then
        echo "pane $pane: folder $cwd is gone, using $alt (moved)" >> "$log"; dir=$alt
      else
        echo "pane $pane: folder $cwd is gone, opening in $HOME instead" >> "$log"; dir=$HOME
      fi
    fi
    case "$kind" in
      opencode)
        if [ -n "$arg" ]; then
          cmd="cd $(printf '%q' "$dir") && opencode -s $(printf '%q' "$arg")"
          what="opencode session $arg"
        else
          cmd="cd $(printf '%q' "$dir") && opencode"
          what="opencode, started fresh: no session id was found"
        fi ;;
      claude) cmd="cd $(printf '%q' "$dir")"; what="a shell: Claude session $arg ran here, but has no entry to resume" ;;
      other)  cmd="cd $(printf '%q' "$dir")"; what="a shell: it ran $arg, which is not restarted" ;;
      *)      cmd="cd $(printf '%q' "$dir")"; what="a shell" ;;
    esac
    np=$((np + 1))
    echo "reopen pane $pane in $dir as $what: $cmd" >> "$log"
    out+=("$dir"$'\t'"$(basename "$dir")"$'\t'"$cmd")
  }

  while IFS=$'\t' read -r k a b c d; do
    case "$k" in
      entry) plan_entry "$a" ;;
      pane) plan_pane "$a" "$b" "$c" "${d:-}" ;;
    esac
  done < <(ordered_entries "$panes_file")
  # Entries that appeared while plan ran (written under a new name by another
  # program) would otherwise be missed. Look again until nothing new shows up.
  for _ in 1 2 3; do
    local -a extra=()
    for f in "$SESS_DIR"/*.json; do
      [ -e "$f" ] || continue
      [ -n "${seen[$(basename "$f" .json)]:-}" ] || extra+=("$f")
    done
    [ ${#extra[@]} -gt 0 ] || break
    for f in "${extra[@]}"; do
      echo "found $(basename "$f" .json) after the first pass" >> "$log"
      plan_entry "$f"
    done
  done
  # Release the lock before printing: the caller spawns tabs as it reads, and
  # their hooks and snapshots must not wait for us.
  exec 9>&-
  [ ${#out[@]} -gt 0 ] && printf '%s\n' "${out[@]}"
  return 0
}

wait_for_mux() {
  local n=0
  until ft list >/dev/null 2>&1; do
    n=$((n + 1)); [ $n -ge 60 ] && return 1
    sleep 1
  done
}

# Resume sessions into an already running mux server, for example the ones plan
# held back over the limit. (The mux-startup handler in wezterm.lua uses `plan`
# directly instead.) The CLI cannot set a tab title; Claude sets it once it runs.
restore() {
  exec >> "$STATE_DIR/restore.log" 2>&1
  wait_for_mux || { echo "mux not reachable, giving up"; return 1; }
  local cwd title cmd pane window_id
  window_id=$(ft list --json | jq -r '.[0].window_id // empty')
  while IFS=$'\t' read -r cwd title cmd; do
    if pane=$(spawn_tab "$window_id" "$cwd" "$cmd"); then
      echo "spawned pane $pane for $cwd ($title)"
      [ -n "$window_id" ] || window_id=$(ft list --json | jq -r --argjson p "$pane" '.[] | select(.pane_id==$p) | .window_id')
    else
      echo "could not spawn a tab for $cwd ($title)"
    fi
  done < <(plan)
}

# A terminal name from a session title: [a-z][a-z0-9_-]{0,31}.
herdr_name() {
  local n
  n=$(printf '%s' "$1" | tr 'A-Z' 'a-z' | sed 's/[^a-z0-9_-]\{1,\}/-/g; s/^[^a-z]*//; s/-*$//' | cut -c1-32)
  printf '%s' "${n:-agent}"
}

# The old terminal of a session after a reboot, as `hc get` JSON: by address
# $1 first, then by name $2. A kept terminal reads as "finished" until the core
# gives it its shell, so wait up to 5 s for it to come back live.
hc_standin() {
  local key got n
  for key in "$1" "$2"; do
    [ -n "$key" ] || continue
    got=$("$HC_BIN" get "$key" --json 2>/dev/null) && jq -e '.address' <<<"$got" >/dev/null 2>&1 || continue
    n=0
    while [ "$(jq -r '.state' <<<"$got")" != live ] && [ "$(jq -r '.keep // false' <<<"$got")" = true ] && [ $n -lt 10 ]; do
      n=$((n + 1)); sleep 0.5
      got=$("$HC_BIN" get "$key" --json 2>/dev/null) || break
    done
    printf '%s\n' "$got"
    return 0
  done
  return 1
}

# Run a resume script inside an idle stand-in shell ($1, its fish pid $3). The
# script's first step writes "$2.started", which is the proof it ran.
# Returns 0 when the script started, 1 when nothing was typed (the shell was
# busy or hc failed), 2 when it was typed but did not start.
hc_resume_in_standin() {
  local addr=$1 script=$2 pid=$3 fg n=0
  rm -f -- "$script.started"
  # Check again right before typing: the same fish in front, with no children.
  fg=$("$HC_BIN" get "$addr" --json 2>/dev/null | jq -r '.foreground.pid // empty' 2>/dev/null)
  [ -n "$pid" ] && [ "$fg" = "$pid" ] && [ -z "$(pgrep -P "$pid")" ] || return 1
  # ctrl+c in fish clears the whole command line, all lines of it.
  "$HC_BIN" keys "$addr" ctrl+c >/dev/null 2>&1 || return 1
  # The leading space keeps the line out of fish history.
  "$HC_BIN" send "$addr" " exec bash $(printf '%q' "$script")" >/dev/null 2>&1 || return 1
  while [ $n -lt "${CLAUDE_PERSIST_STANDIN_WAIT_TICKS:-40}" ]; do
    [ -e "$script.started" ] && return 0
    n=$((n + 1)); sleep 0.25
  done
  return 2
}

# Resume the sessions that ran in a herdr-core (hc) terminal on this machine.
# hc never reruns a program after a reboot, so this does it, with these checks:
# only sessions whose Claude was running at the last snapshot, with a
# transcript and an existing folder. Each resumes inside its old terminal (the
# idle stand-in shell hc keeps), so its name, space and tab stay as they were.
# Without an idle stand-in it gets a new terminal in its old space and tab.
# claude-persist-hc.service runs this each time hc-core.service starts.
restore_hc() {
  mkdir -p "$SESS_DIR" "$STATE_DIR/restored" "$STATE_DIR/hc-run"
  exec >> "$STATE_DIR/restore.log" 2>&1
  echo "=== restore-hc $(date -Is)"
  local n=0
  until "$HC_BIN" server status --json 2>/dev/null | jq -e '.pid' >/dev/null 2>&1; do
    n=$((n + 1)); [ $n -ge 60 ] && { echo "hc core not running, giving up"; return 1; }
    sleep 1
  done
  # A fresh core gives the kept (parked) terminals their shells about 1.5 s
  # after it starts; until then they read as "finished". On 2026-11-22 this ran
  # 1 s too early, missed every stand-in, and put sessions outside their space
  # or in a new tab beside the old shell. Wait until the core is settled.
  local settle=${CLAUDE_PERSIST_HC_SETTLE_MS:-5000} up
  n=0
  while up=$("$HC_BIN" server status --json 2>/dev/null | jq -r '.uptime_ms // empty' 2>/dev/null) \
        && [ -n "$up" ] && [ "$up" -lt "$settle" ] && [ $n -lt 30 ]; do
    n=$((n + 1)); sleep 0.5
  done
  local -A live=()
  local a f sid cwd transcript script name lp space
  [ -f "$LIVE" ] && while IFS= read -r a; do [ -n "$a" ] && live[$a]=1; done < <(tail -n +2 "$LIVE")
  lp=$(fish -lc 'string join : $PATH' 2>/dev/null)
  lock_state
  for f in "$SESS_DIR"/*.json; do
    [ -e "$f" ] || continue
    [ "$(jq -r 'has("hc")' "$f" 2>/dev/null)" = true ] || continue
    sid=$(jq -r '.session_id // empty' "$f"); cwd=$(jq -r '.cwd // empty' "$f")
    transcript=$(jq -r '.transcript // empty' "$f")
    if session_running "$sid"; then echo "skip $sid: still running"; continue; fi
    if [ -z "${live[$sid]:-}" ]; then
      echo "drop $sid ($cwd): not running at the last snapshot"; mv "$f" "$STATE_DIR/restored/"; continue
    fi
    if [ -n "$transcript" ] && [ ! -s "$transcript" ]; then
      echo "drop $sid ($cwd): no transcript"; mv "$f" "$STATE_DIR/restored/"; continue
    fi
    if [ ! -d "$cwd" ]; then
      echo "drop $sid: folder $cwd is gone"; mv "$f" "$STATE_DIR/restored/"; continue
    fi
    trust_folder "$cwd" "$STATE_DIR/restore.log"
    script="$STATE_DIR/hc-run/$sid.sh"
    {
      echo '#!/bin/bash'
      [ -n "$lp" ] && echo "export PATH=$(printf '%q' "$lp")"
      echo ": > $(printf '%q' "$script.started")"
      echo 'unset LD_PRELOAD AIOLOS_RC_PORT AIOLOS_RC_SCOPED CLAUDECODE CLAUDE_CODE_ENTRYPOINT ANTHROPIC_BASE_URL CLAUDE_CODE_CHILD_SESSION'
      resume_cmd "$f"
      echo 'exec fish -l'
    } > "$script" || { echo "could not write $script"; continue; }
    name=$(jq -r '.hc.name // empty' "$f")
    [ -n "$name" ] || name=$(herdr_name "$(tab_title "$transcript" "$cwd")")
    # An earlier restore may have had to add the session's id to the name.
    local was_name="$name"
    name="${name%-"${sid:0:4}"}"
    space=$(jq -r '.hc.space // empty' "$f")
    local saved_tab saved_term saved_name
    saved_tab=$(jq -r '.hc.tab // empty' "$f")
    saved_term=$(jq -r '.hc.terminal // empty' "$f")
    saved_name=$(jq -r '.hc.name // empty' "$f")
    mv "$f" "$STATE_DIR/restored/"
    # hc keeps each old terminal across the reboot as a plain shell under the
    # old name and in the old herdr space (2026-11-18: all 38 sessions came back
    # under name-xxxx outside any space, in tabs named "1"). Start the session
    # in its old space and tab (herdr.tab, full id: the app adds it to that
    # tab, which keeps its name), and remove the stand-in when it is an idle
    # shell.
    local old="" fg="" fgpid="" tab="" standin="" oldaddr=""
    # The stand-in is the terminal the session ran in: hc keeps its address
    # across the reboot. Find it by that address first, by name second (the
    # saved name can be missing, and a name from the title then misses it).
    if old=$(hc_standin "$saved_term" "$was_name"); then
      oldaddr=$(jq -r '.address' <<<"$old")
      # The name the terminal had, when none was saved.
      if [ -z "$saved_name" ]; then
        local oname; oname=$(jq -r '.name // empty' <<<"$old")
        [ -n "$oname" ] && was_name=$oname name="${oname%-"${sid:0:4}"}"
      fi
      [ -n "$space" ] || space=$(jq -r '.labels["herdr.space"] // empty' <<<"$old")
      if [ "$(jq -r '.labels["herdr.space"] // empty' <<<"$old")" = "$space" ]; then
        tab=$(jq -r '.labels["herdr.tab"] // empty' <<<"$old")
        # Most terminals carry no herdr.tab label: ask the herdr app.
        if [ -z "$tab" ] && [ -z "$saved_tab" ]; then
          [ -n "${HC_APP_LS+x}" ] || HC_APP_LS=$(timeout 5 "$HERDR_APP_BIN" ls 2>/dev/null || true)
          tab=$(jq -r --arg t "$oldaddr" '[.spaces[]?.tabs[]? | select(any(.terminals[]?; .terminal == $t)) | .id][0] // empty' \
            <<<"$HC_APP_LS" 2>/dev/null)
        fi
      fi
      fg=$(jq -r '.foreground.name // empty' <<<"$old"); fgpid=$(jq -r '.foreground.pid // empty' <<<"$old")
      [ "$(jq -r '.state' <<<"$old")" = live ] && [[ "$fg" =~ ^(fish|bash|zsh|sh)$ ]] && [ -n "$fgpid" ] \
        && [ -z "$(pgrep -P "$fgpid")" ] && standin=$oldaddr
    fi
    [ -n "$tab" ] || tab="$saved_tab"
    local -a lbl=()
    [ -n "$space" ] && lbl=(--label "herdr.space=$space")
    [ -n "$tab" ] && lbl+=(--label "herdr.tab=$tab")
    # Resume inside the stand-in itself. It keeps its address, name, space and
    # tab, so the window's layout stays as it was. Starting a new terminal and
    # removing the stand-in lost 15 space names and 14 tab names on 2026-11-26:
    # the window reconnected after the restore and dropped the tabs whose
    # terminals were gone.
    if [ -n "$standin" ]; then
      local rc=0
      hc_resume_in_standin "$standin" "$script" "$fgpid" || rc=$?
      if [ $rc -eq 0 ]; then
        echo "resume $sid ($cwd) in stand-in $standin ($was_name)"
        continue
      elif [ $rc -eq 2 ]; then
        # Typed, but the start was not seen. Starting a second copy would run
        # the session twice, so leave it and say so.
        echo "sent resume of $sid to stand-in $standin ($was_name), start not confirmed: check it"
        continue
      fi
      # Busy now: leave it running, and start the session beside it.
      echo "stand-in $standin ($was_name) was not idle: start $sid in a new terminal"
      standin=""
    fi
    # No usable stand-in: start a new terminal. When a busy stand-in still
    # holds the name, the second run adds the session id (cut first, since
    # herdr_name stops at 32 characters).
    if "$HC_BIN" run --bg --name "$name" "${lbl[@]}" --cwd "$cwd" -- bash "$script" >/dev/null 2>&1; then
      echo "resume $sid ($cwd) in hc terminal $name${tab:+ (tab $tab)}"
    elif "$HC_BIN" run --bg --name "$(herdr_name "${name:0:27}")-${sid:0:4}" "${lbl[@]}" --cwd "$cwd" -- bash "$script" >/dev/null 2>&1; then
      echo "resume $sid ($cwd) in hc terminal ${name:0:27}-${sid:0:4}${tab:+ (tab $tab)}"
    else
      echo "could not start $sid in hc"
    fi
  done
  exec 9>&-
}

list() {
  local f found=""
  for f in "$SESS_DIR"/*.json; do
    [ -e "$f" ] || continue
    found=1
    jq -r '"\(.session_id)  \(.name // "-")  pid=\(.pid)  \(.cwd)  \((.launcher // []) + .flags | join(" "))"' "$f"
  done
  [ -n "$found" ] || echo "no recorded sessions"
}

# Sourced (by claude-persist.test.sh): define the functions only.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

case "${1:-}" in
  hook-start) [ -d /run/systemd/system ] && hook_start ;;
  hook-end)   [ -d /run/systemd/system ] && hook_end ;;
  capture)    capture "${2:-}" ;;
  snapshot)   snapshot
              # restore reads $LIVE after a reboot. snapshot gives up without a word when the mux
              # server is off or does not answer, and this script ends with 0: so check the result.
              # 15 minutes, because one missed answer (or a restart of the server) is normal.
              # Only with --check, which the timer's service passes. Never for the ExecStop of
              # frankenterm-mux.service: a failed ExecStop makes Restart=on-failure start the
              # server again after it ended well. The check only reads; it changes no file.
              [ "${2:-}" = --check ] || exit 0
              age=$(( $(date +%s) - $(stat -c %Y "$LIVE" 2>/dev/null || echo 0) ))
              # After a boot the list is from before it: count from the boot (tests set the uptime).
              up=${CLAUDE_PERSIST_UPTIME:-$(cut -d. -f1 /proc/uptime)}
              [ "$age" -le "$up" ] || age=$up
              [ "$age" -lt 900 ] || { echo "claude-persist: the list of running sessions was not saved for $((age / 60)) minutes" >&2; exit 1; } ;;
  plan)       plan ;;
  panes)      ft list --json 2>/dev/null | { l=$(cat); pane_rows "$l"; } ;;
  restore)    restore ;;
  restore-hc) restore_hc ;;
  list)       list ;;
  forget)     rm -v "$SESS_DIR/${2:?entry key}.json" ;;
  resume-cmd) resume_cmd_inner "${2:?entry file}" ;;
  respawn)    f=${2:?entry file}; [ -f "$f" ] || { echo "no entry file $f" >&2; exit 1; }
              spawn_tab "${3:-}" "$(jq -r .cwd "$f")" "$(resume_cmd "$f")" || exit 1 ;;
  *) sed -n '2,/^$/p' "$0"; exit 1 ;;
esac
[ "${2:-}" = --check ] && [ -n "${LIST_KEPT:-}" ] && exit 1   # only the timer's service passes --check
exit 0
