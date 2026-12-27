---
name: herdr-sessions
description: Find, inspect, make, freeze, thaw, wake, kill and revive the Claude sessions that run in herdr-core (hc) and the herdr-app window, on the office and home desktops. Use when listing which sessions run where, finding the session in a space or terminal, making a new space for an agent (which sidebar folder it goes in), freezing an idle space to free memory or thawing one, killing a space (closing it and its worktree, keeping the Claude session) or reviving a killed one, waking a frozen session for one job (space-wake, also when a SendMessage says "not reachable"), when a manager loop looks for spaces to freeze, when memory is tight because of many idle Claude processes, or when the user says "freeze", "thaw", "kill", "revive", "killed spaces", "park this session", "frozen spaces" or "snowflake". Also for scheduled agents: running one now, leaving it an inbox message (agent-inbox), its timers and run log (agent-run, agent-schedule).
---

# Herdr sessions: find, freeze, thaw

Every Claude session on both desktops runs in a herdr-core terminal (`hc`), shown in the
herdr-app window. The window groups terminals into spaces and tabs. This skill covers
finding sessions and the Freeze and Thaw feature of Oystein's krog layout.

## Find sessions

```sh
hc ls --json                     # every terminal on both desktops: address, name, agent, cwd, status, where
hc get t13 --json                # one terminal, with labels (herdr.space, herdr.tab, where, herdr.frozen)
herdr-app ls                     # spaces and tabs with ids, and which are active in the window
```

- Addresses like `t13` are on this desktop, `home/t1n` on the home desktop (from the office).
  They change after a reboot. Store space ids and Claude session ids, not addresses or names.
- A Claude session maps to its terminal, space and tab through
  `~/.local/state/claude-persist/sessions/<sid>@<project-dir>.json` (field `.hc`), refreshed
  every 30 s. Each desktop has its own folder.
- `status` is `working`, `blocked` (waiting for the user), `idle`, `done` or `error`.

## Make a new space from an agent

**Not for a handover.** Oystein, 2026-12-27: never hand a session's work over to a new session that is
a copy of it. "Hand over" and "kill this session" mean that a session that already runs takes the work and
the old one ends, so fewer sessions run. A long context or a large log is no reason for a new session.
The full rule is in the global `AGENTS.md`, "Never hand over to a clone". The only exception is a move to
another machine that a person asked for.

Oystein, 2026-11-23: spaces that agents make kept landing at the bottom of the sidebar,
outside every folder. When you make a space for a new agent or task, choose its sidebar
folder on purpose.

Two kinds of "folder", do not mix them up:

- The **working directory** of its first terminal: `herdr-app do space.new --folder DIR`.
- The **sidebar folder** that groups spaces in the window (Managers, Company, Machine and
  tools, Swing Catalyst, ...). The `space-folders` mod keeps these in
  `~/.config/herdr-space-folders.json` (`list` of folders, `of` maps space id to folder id).
  `space.new` knows nothing about them.

Use `herdr-space-new`, never a bare `herdr-app do space.new`:

```sh
herdr-space-new --name eng-123 --cwd ~/work/desktop/eng-123 --argv '["claude"]' \
  --task "Implement ENG-123"                  # same sidebar folder as your own space
herdr-space-new --name ledger-fix --group "Machine and tools" --cwd ~/src/cass ...
herdr-space-new --name scratch --group none ...    # no folder, only when nothing fits
```

Before you run it, decide:

1. **Which folder.** The default is your own space's folder, and it is right when the new
   space is part of your work (a lane, a helper, a follow-up). Pick another when the new
   work belongs to another area: a manager goes in Managers, monorepo and product work in
   Swing Catalyst, company admin in Company, machine, tool and dotfiles work in Machine and
   tools. `--group bogus` lists the folders that exist. Do not make a new folder; ask
   Oystein if none fits.
2. **A clear name** (`--name`, required). Name the task, not the tool.
3. **Focus.** It stays in the background (`--focus false`) unless Oystein asked to see it.

Say in your report which folder you put it in. The script labels the new space's
terminals `herdr.space-folder=<folder id>` and `herdr.space-after=<your space id>`; the
helm sidebar files the space from those labels and nests it under yours, as a child in a
tree (since 2026-12-18). The link is stored in `~/.config/herdr-space-tree.json`
(`parent` maps space id to parent space id, `""` for a space taken out of its parent), so
it outlives the terminals. Oystein folds a parent's children with the arrow on its row, and
moves a space with drag and drop or the space menu ("Put under", "Move out of"). It works on
this computer only for now. For a remote space, use `space.new --machine` and tell Oystein
it needs filing by hand.

## Freeze and Thaw

Freeze stops the programs in one space: Claude exits cleanly and the other programs get TERM.
Then (freeze.sh version 2, 2026-11-30) the space's idle shells close and the space shows one
"Frozen" tab with a Thaw button in the middle (Enter presses it). Without a herdr-app window on
that machine the shells stay, as before. Thaw starts each program again in its old tab, with
Claude resumed through `--resume <session>`, names the tabs again and closes the Frozen tab. A frozen space keeps a snowflake in
the spaces list and stays frozen across reboots and core restarts until someone thaws it.

This is not the cgroup freeze of `freeze-job.sh`. That one keeps a process in memory, stopped.
Here the programs exit and their memory is freed.

The engine is a script on each desktop:

```sh
F=~/.config/herdr-app/mods/space-freeze/freeze.sh
bash $F plan SPACE           # JSON: each terminal's kind, status, session, resume command, pid
bash $F freeze SPACE [NAME]  # stop the programs, save how to resume them, label the terminals
bash $F thaw SPACE           # start them again, clear the saved state and labels
bash $F list                 # JSON: frozen spaces on this desktop
```

- SPACE is the space id as this desktop's core knows it (`sp…`, without `home/`). Get it from
  a terminal's `herdr.space` label.
- Run it on the desktop that owns the space. For a home space from the office:
  `ssh home 'bash ~/.config/herdr-app/mods/space-freeze/freeze.sh plan SPACE'`.
- Freeze refuses when an agent in the space is `working` or `blocked`.
- Freeze keeps a reflink copy of each Claude transcript in
  `~/.local/state/space-freeze/transcripts/<session>/`, and thaw puts a missing transcript back
  from it. If both are gone, thaw keeps the space frozen and names the session in `errors`.
  Spaces frozen before 2026-11-20 evening get their copy with `bash $F backup SPACE`.
- State lives in `~/.local/state/space-freeze/<SPACE>.json`. Frozen terminals carry the label
  `herdr.frozen=<kind>`; that label is what the window shows, on both desktops, within a second.
- Oystein can also Freeze and Thaw by right-clicking a space, and hide frozen spaces with the
  snowflake button in the spaces header or `ctrl-alt-h`.
- Keys (krog and krog-next): `ctrl-alt-z` freezes the shown space (asks first) or thaws it,
  `ctrl-alt-k` kills it (asks first). The space menu shows each item's key; `ctrl-shift-/`
  lists every key.

What a freeze loses: anything that lives only in the Claude process. That is a `/goal`,
background shells and Monitors, and an unanswered question. Thaw resumes the conversation, not
those. So a session that has any of them must not be frozen by anyone but Oystein.

A `/loop` wakeup and session-only cron jobs are kept (since 2026-12-07). Freeze saves when the
session next has something to do as `wake_at` in the state file (`bash $F list` shows it, in
epoch seconds). `space-wake-due.timer` runs `space-wake --due` every minute on each desktop: a
frozen space whose `wake_at` has come is thawed, its resume prompt runs the tick or cron job,
and it is frozen again when the next wakeup is at least 55 minutes away. A thaw or kill removes
the state file, so it cancels the wakeup too. Thaw at any other time re-arms the loop for its
original time.

Freeze compacts first (since 2026-12-07) when a Claude's context is over 150k tokens, its last
turn ended under 50 minutes ago (the cache is still warm), and it has a wakeup or an open
`/goal`. It types `/compact`, waits for that turn, then stops the session, so every later thaw
reloads the summary and not the whole context. This can add a minute or two to a freeze. The
freeze output lists them under `compacted`; `FREEZE_COMPACT=0` turns it off.

## Freeze your own space

`space-freeze-self` (2026-12-15): run it as the last command of your turn to have your own
space frozen after the turn ends. It refuses now, and queues nothing, if anything else would
block the freeze: a left-behind job, another agent working, a `/goal`, or a wakeup or cron job
under 55 minutes away. Otherwise a detached unit waits until your terminal has been idle for
20 s and freezes the space. `--dry-run` only checks. Log:
`~/.local/state/space-freeze/self-<space>.log`. Clipboard holders (`wl-copy`, `xclip`, `xsel`)
no longer count as jobs (herdr-helm e27a978).

A `/goal` holds a space, and only typed input clears it. A session that has handed its
goal's work over in writing ends its own goal with
`session-done --note "..." --handover "<who owns it now, or why it is met>" --clear-goal`
(2026-12-15). After the turn ends, session-reaper types `/goal clear` into its terminal (this
does not cancel the done record) and then judges the space as usual. `--handover none` is
refused.

## Wake a frozen session for one job

A SendMessage to a frozen session fails with "not reachable". Do not stop there: wake it, unless
its context is over about 200k tokens and the job is small. A wake writes the whole context to
the cache again at twice the input price, and `space-wake` does not check the size. For a big session, leave
the message in its inbox (`agent-inbox NAME "text" --from ME`), or do the job in a session that
already runs, with a subagent and a short brief. Do not start a new session for it.

```sh
space-wake SPACE "Check your hub inbox and answer what is there."
```

`space-wake` thaws the space, labels its terminals `herdr.autothawed=1`, types the job into
its Claude once it is ready, waits until the job is done, and then freezes the space again.
It runs in its own user unit and returns at once. It freezes again only if nobody typed in
the session after the job, the session has no `/goal`, open question, jobd job or background
shell, no `/loop` wakeup or cron job in the next 55 minutes, and the label is still there. Otherwise it leaves the space running and
says why. The log ends with one `result:` line: `~/.local/state/space-wake/<SPACE>.log`.

- Find SPACE with `bash $F list` (the frozen spaces, by name). For a home space, run it there:
  `ssh home space-wake SPACE "..."`.
- Hub messages wait in the server inbox, so "check your hub inbox" is enough for hub mail.
- `--terminal tXX` picks the Claude in a space with more than one; `--max-hours N`
  (default 4) is how long it waits for the job.
- Oystein can take a woken space over at any time: anything he types stops the refreeze.
- `space-wake SPACE --scheduled` wakes a space for its own `wake_at` without job text: the
  resume prompt runs what is due. `--due` starts it for every space whose time has come, once
  per `wake_at` (`~/.local/state/space-wake/<SPACE>.due`).

## Kill and Revive

Kill is the deeper sleep below Freeze (Oystein, 2026-11-25). A frozen space keeps its tabs and
worktree. A killed space keeps only what brings the work back: each Claude session
(the transcript stays forever), the space's name, sidebar folder and tab names, and each
worktree's repo, branch and commit. The space closes with its shells.

```sh
space-kill kill SPACE [--dry-run]   # Oystein's kill; also for an agent he asked
space-revive SPACE                  # back: worktree, saved changes, a new space, Claude resumed
space-killed                        # JSON: the killed spaces on this desktop
space-kill drain                    # removes queued worktrees; its timer runs at 22:40
```

- A linked worktree (grove lane or plain `git worktree`) is not removed at once. It waits in a
  queue that `space-kill-drain.timer` empties at 22:40, one at a time under
  `/var/tmp/claude/grove-delete.lock`, because grove deletes stall the disk by day. The branch
  always stays, local and remote. A main checkout (`~`, `~/work/ifkb`) is never removed, and
  neither is a worktree another space's terminal uses.
- Oystein's kill saves uncommitted changes, untracked files too, as a commit on
  `refs/space-kill/<SPACE>/<lane>`, and pins HEAD on `refs/space-kill/<SPACE>/<lane>-head`.
  Gitignored files (build output, a local `.env`) are not saved.
- Revive before 22:40 just reopens the worktree that is still there. After it, the worktree
  comes back at the same path on the same branch, so `claude --resume` finds the transcript,
  and the saved changes are put back.
- Kill refuses what Freeze refuses (an agent working or blocked) and also a `/loop`, `/goal`,
  open question or jobd job, and the protected spaces listed under Auto-freeze.
- State: `~/.local/state/space-kill/` (one record per killed space, `queue/`, and
  `history.jsonl`, which is never cleared).
- Run it on the desktop that owns the space: `ssh home space-kill kill SPACE` for home.
- In herdr-app (krog and krog-next): right-click a space and pick "Kill space…" (it asks once,
  and counts as Oystein's own kill). An "N killed" row under the spaces list opens the Killed
  list (name, folder, when, by whom) with Revive. Both are helm parts (`kill`, `killed`).

## Auto-freeze (manager-office and manager-home)

Oystein, 2026-11-20: idle Claude sessions use too much memory on both desktops, and he wants
spaces he is not using frozen automatically instead of closed, so he can find and resume them
later. manager-office does this for the office desktop (since 2026-11-30, merged from manager-efficiency) and manager-home for home, as part of
their loop. Each manager only freezes spaces on its own desktop.

A space may be frozen when **all** of these hold:

1. Every terminal in it is either a Claude session or a plain shell (`freeze.sh plan`: `kind`
   is `claude` or `shell`). A space running anything else (a server, a build, a tail, a REPL)
   is skipped.
2. Every Claude in it is `idle` or `done`, and has been for at least **4 hours** (2 hours while
   memory is tight: MemAvailable under 20% of RAM or swap use rising). Measure with the
   transcript's last write time (`.transcript` in the claude-persist entry). A Claude on a
   `/loop` or session cron whose next wakeup is at least 55 minutes away needs only 2 minutes
   since its last tick ended: the cache is cold by its next tick anyway, and the wakeup thaws
   it. ScheduleWakeup caps a `/loop` delay at 60 minutes, so for a loop this holds only in the
   few minutes right after a tick; after the first freeze, space-wake freezes it again after
   each tick. (The cache lasts 60 minutes; 55 leaves a margin.)
3. Nothing would be lost: for each Claude, `python3 ~/.claude/hooks/claude-persist-resume.py
   <transcript> freezable` prints nothing. Any output means a `/goal`, or a `/loop` wakeup or
   session cron job less than 55 minutes away, so skip the space. An open question shows as
   status `blocked`, and a cut-off turn as `working`.
4. No jobd job from that session is queued or running, and the session has no background
   shell, Monitor, background subagent or workflow still running. `freeze.sh freeze` refuses
   these itself (since 2026-12-07) and says which; never retry with `FREEZE_FORCE=1`.
5. The space is not shown in either herdr-app window right now (`herdr-app ls` on office, and
   `ssh home herdr-app ls`, `active` space), and Oystein has not typed in it for 4 hours.
6. It is not a protected space: agentic-oystein, the session in space "herdr mods", and any
   space with a terminal labelled `herdr.nofreeze=1` (`hc label tXX herdr.nofreeze=1` protects
   it). manager-* sessions are no longer protected by name (manager-agentic, 2026-12-07): a
   looping manager may sleep between ticks under rules 1 to 5. manager-office and
   manager-agentic carry `herdr.nofreeze=1`.
7. No terminal in it has `herdr.autothawed=1`. That space belongs to a running `space-wake`,
   which freezes it again itself; leave it alone.

How to run it:

- At most 5 freezes per loop tick, one at a time, re-checking `plan` right before each freeze.
- Never thaw automatically. Thaw is Oystein's call.
- Report every freeze in the tick report: space name, the sessions in it, how long they were
  idle, and the memory freed (RSS of the Claude processes before the freeze, from `/proc`).
- If a freeze reports `failed` terminals, leave the space alone and report it.

Auto-kill (Oystein, 2026-11-25): the same managers may kill a space on their own desktop that
has been frozen for 14 days or more: `space-kill kill SPACE --by <manager name>`. The script
refuses a younger freeze, and a worktree with uncommitted changes or unpushed commits; then
tell the session's owner, or Oystein, to commit or push. Report every kill in the tick report:
space name, sessions, how long it was frozen, the worktrees queued for removal.

## Finished sessions: session-done and session-reaper

Oystein, 2026-12-08: freeze frees memory, but finished spaces still piled up. `session-reaper`
finds sessions whose work is done, makes sure they handed over, and kills their space through
`space-kill` (revivable, transcript kept). Code: `~/.dotfiles/bin/session-reaper`, with
`session-done` as a link to it. It runs from `session-reaper.timer` every hour at :17 on each
desktop, on that desktop's spaces only.

A session marks itself:

```sh
session-done --note "what was done" --handover "who got what, or none" [--oystein "decision"]
session-done --not-done --why "what it waits for" --days 3
session-done --clear
```

The reaper:

```sh
session-reaper scan [--space NAME] [--json]   # verdict per space, changes nothing
session-reaper tick                           # what the timer runs
session-reaper approve NAME                   # Oystein's yes for a big session the judge called done
session-reaper judge SID                      # Sonnet reads the transcript tail
session-reaper log 20                         # asks, kills, refusals (log.jsonl, append only)
```

Verdicts: `skip` (protected, scheduled agent, remote, shown in the window, no Claude),
`active` (activity in the last 24 hours), `held` (a `/goal`, `/loop` or cron, working or
blocked, a jobd job, a background shell or monitor, an open PR on its branch, or "not done"
until its date), `done` (every Claude in the space ran `session-done` and nobody typed after
it), `candidate` (idle 24+ hours, nothing held: ask it), `asked` (asked in the last 3 days, no
answer), `big` (a candidate whose context is over 200k tokens).

What a tick does in live mode: kill up to 3 `done` spaces with
`space-kill kill SPACE --by session-reaper --done` (no 14-day wait, but dirty or unpushed
worktrees are still refused); ask up to 3 candidates (frozen: `space-wake`, live: `hc send`),
and the session answers with `session-done`; judge up to 5 `big` sessions with a fresh Sonnet
on the transcript tail, never waking them. Since 2026-12-14 a big session that the judge calls
done or abandoned, and that has been idle for 48 hours or more, is killed without Oystein's yes.
Once a day after 08:00 it writes
`~/.local/state/session-reaper/digest-DATE.md` and puts a one-line pointer in
manager-agentic's inbox: kills, would-kills, the other big sessions with the judge's verdict (Oystein
answers with `session-reaper approve NAME`), and the `--oystein` decisions in one list.

Mode is in `~/.config/session-reaper.conf` (`mode=dry-run` or `mode=live`). Dry run logs
`would-ask` and `would-kill` and judges, but asks nothing. It kills nothing either when the file
also says `done_now=off`. Without that line, spaces that ran `session-done` are killed in a dry run
too. The reaper has been on hold since 2026-12-24 (`mode=dry-run`, `done_now=off`), so
`session-done` closes nothing for now. Read the file to see the state today.

## Keep a session from being frozen

`hc label <address> herdr.nofreeze=1` on any terminal in the space. Remove with
`hc label <address> herdr.nofreeze=`.

## Which Chrome profile a link opens

Ctrl-click on a web link in a herdr-app terminal opens Chrome through the `chrome-profile` mod
(dotfiles `setup/herdr/files/mods/chrome-profile`):

1. The terminal's label `herdr.browser=work` or `herdr.browser=personal` wins.
2. Otherwise the machine that runs the terminal: a home terminal opens the personal profile,
   an office terminal the work profile.

Chrome opens on the desktop whose window was clicked, through `~/.local/bin/chrome-work` or
`chrome-personal`. Set the label only when a session's links belong to the other profile, for
example personal work in an office session: `hc label <address> herdr.browser=personal`.
Remove it with `hc label <address> herdr.browser=`.

## Scheduled agents

Some long-running agents do not stay alive. They run on a schedule, as a fresh Claude
session in their own space, and end after one round of their loop (since 2026-11-26, first
manager-security). Their memory is a working state file plus an ee store, not the
conversation. The full description is in the life repo, `agents/README.md`, "Scheduled agents".

```sh
agent-schedule list                         # scheduled agents on this desktop, next run, last result
agent-inbox NAME "text" --from ME           # leave a message for its next run
agent-inbox NAME "text" --from ME --urgent  # start a run now, or tell the run that is going
agent-run NAME --why "by hand"              # start one run now
agent-schedule sync                         # rewrite the timers after a Runs: line changed
```

- Never freeze a scheduled agent's space, and never thaw-resume its old session: that loads
  the whole old context again. Its terminal is a shell between runs; that is normal.
- SendMessage cannot reach it between runs. Use `agent-inbox`.
- Its run log is `~/.local/share/agents/NAME/runs.log`. A run that stayed open says why
  (someone typed in it, questions for Oystein, something still running).
- On castor, each company agent's home (`/home/mgr-*`) holds its tokens. Read only named
  files there (its state file, runs.log, inbox, a verdict file). Never run a recursive grep
  or find over a whole mgr-* home, since that reads the token files too (manager-security,
  2026-12-01).

Status for the herdr window: `agent-run` sets labels on the agent's terminal.
- `herdr.agent`: the agent's name.
- `herdr.agent-state`: `running`, `open` (left open after a run; read `herdr.agent-last-result`) or `waiting` (between runs).
- `herdr.agent-next-run` and `herdr.agent-run-started`: times as `YYYY-MM-DD HH:MM`.
- `herdr.agent-last-result`: the time and the last line of the run log.

`agent-schedule list --json` prints one JSON line per scheduled agent. Fields: `agent`, `space`, `terminal`, `schedule`, `next_run`, `running`, `inbox_items`, `last_result`, `state_file`, `log`.

In the herdr window (space-folders and space-freeze mods, 2026-11-26), a scheduled space shows
a tag after its name: `running`, `open`, or the next run (`⏲ 17:00`, `⏲ fri 08:00`). Its
right-click menu has "Run agent now" in place of Freeze and Thaw.
