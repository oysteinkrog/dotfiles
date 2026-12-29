---
name: session-memory
description: See how much memory the Claude Code sessions on this desktop use, and restart old or large ones without losing the conversation (session-refresh). Use when memory is tight because of many or old Claude sessions, when a session has been open for days, when the user says "restart the sessions", "sessions are getting fat", "free memory from agents" or "session-refresh", when a session must load a new Claude Code version or plugin, and when session-refresh stopped itself.
---

# Session memory: restart old Claude sessions

A Claude Code session starts at about 200 MB and grows while it stays open. Measured on
2026-12-29 (38 sessions, 28 GB with swap): 250 to 1,360 MB after 1 to 4 days, 475 to 2,540 MB
after 6 days. A restart gives the growth back and keeps the whole conversation. A session with a
very large conversation log stays larger: one with a 365 MB log went from 884 to about 600 MB.

## Commands

```sh
session-refresh list          # sessions that are due: memory, age, and why each one is left alone now
session-refresh list --all    # every session
session-refresh one t42       # restart this one, if it is quiet now
session-refresh auto --dry-run
session-refresh log 20        # the last results, with memory before and after
```

`session-refresh.timer` runs `auto` twice an hour from 08:05 to 21:35, at most 4 restarts a run,
one at a time. The top of `~/.dotfiles/bin/session-refresh` lists when a session is due and
everything that keeps it from being touched.

## What a restart does

It freezes the session's space and thaws it again (skill `herdr-sessions`). Claude ends cleanly
and comes back with `--resume` in the same space and tab. A `/goal`, a `/loop` wakeup and session
crons come back. The terminal address can stay the same or change.

It never forces anything. A session with a running turn, an open question, a background shell, a
subagent or a program of its own is left alone, and the next run looks again.

## When a session is never restarted

`session-refresh list` gives the reason. The common ones:

- **"it waits for something in the background"** or **"a freeze would lose background work"**: the
  session has a background shell or a wait loop. It would not come back after a restart.
  A long job belongs in `job submit --detach`, and an inbox item wakes a session by itself, so
  neither needs a shell. Ask the session to end it. Never stop it yourself.
- **"a job started in this space still runs"**: programs were left behind, often `dbus-broker`
  and `xdg-desktop-portal` from a test window that ended. Ask the session to stop its own.
- **busy for days**: a session with a `/goal` is seldom quiet. Ask it to finish its step, save its
  state and end its turn. Then run `session-refresh one`.
- **"protected by a label"**: `herdr.nofreeze=1` stops only `auto`. `herdr.norefresh=1` stops both.

Never use `FREEZE_FORCE=1`, and never answer a question in another session to make it quiet.

## Old background programs

`session-leftovers` finds endless waits, log watchers, tunnels and servers that sessions left
running for more than a day. It stops nothing. Once a day (`session-leftovers.timer`, 10:20) it asks
each live session, once per item, to end what it no longer needs.

```sh
session-leftovers scan       # what is there now
session-leftovers report 14  # the last 14 runs, to see what keeps coming back
```

What is listed under "without a session" has no owner that can be asked. Look at it yourself, and
stop it only when a rule or the person allows that.

To keep them from coming back, the hook `endless-wait-note` adds a note to a background wait that has
no time limit. When a whole session only waits, it holds no shell: it schedules its next wake-up
(ScheduleWakeup or CronCreate) and ends its turn, so that the space can be frozen meanwhile.

## Leave a session out

- `hc label tXX herdr.norefresh=1`, or
- a line with its session id or space id in `~/.config/session-refresh.skip`. That file is for
  this PC only. Read the comment above a line before you remove it.

## When it stopped itself

If a session does not come back, the tool writes `~/.local/state/session-refresh/stopped`, tells
manager-office or manager-home, and restarts nothing more. Look at that space first:

```sh
cat ~/.local/state/session-refresh/stopped
bash ~/.config/herdr-app/mods/helm/bin/freeze.sh list
bash ~/.config/herdr-app/mods/helm/bin/freeze.sh thaw SPACE
```

The conversation is safe on disk in every case. When the session is back, remove the `stopped`
file.
