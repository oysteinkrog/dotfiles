#!/usr/bin/env python3
"""PreToolUse hook: a note when an agent starts a background wait that has no time limit.

Oystein, 2026-12-29: "yes note only, and also we should say that if the whole session is waiting
for something, then we should use scheduling of the whole space instead". That day one session held
13 waits up to 14 days old, and a session with a live background shell can't be frozen or restarted.

It only adds a note. The command always runs, and any error here is silent. `# noqa: endless-wait`
in the command turns the note off for that command.
"""
import json
import re
import sys

NOTE = (
    "This background wait has no time limit. If its reason goes away, it runs for days, and it keeps this session from being "
    "frozen or restarted. If it only waits, stop it and start it again with a limit, for example `timeout 2h bash -c '...'`. If it "
    "also does work, let it finish and set a limit next time. For a jobd job you "
    "need no wait at all: the job-wake hook wakes you when the job ends. If the whole session is only waiting, hold no shell: "
    "schedule the next look with ScheduleWakeup (up to 1 hour) or CronCreate and end the turn. Then the space can be frozen, "
    "and space-wake-due wakes it on time."
)
LOOP = re.compile(r"(^|[\s;&|('\"])(until|while)\s[^\n]{0,2000}?[;\n]\s*do\b")
FOLLOW = re.compile(r"(^|[\s;&|(])(tail\s([^|;&\n]{0,500}\s)?(-[a-zA-Z0-9]*[fF]\b|--follow)|inotifywait\s[^\n]{0,500}(-m\b|--monitor))")
WATCH = re.compile(r"(^|[;&|(\n])\s*(gh\s+pr\s+checks\b[^\n;|&]{0,500}--watch|gh\s+run\s+watch\b|watch\s+\S)")
# A limit of its own: a counter, or a clock that is compared.
TIMEOUT = re.compile(r"(^|[\s;&|(])timeout\s")
LIMIT = re.compile(r"--timeout|--pid|(until|while)\s+\(\([^)]*[<>]|SECONDS|\$\(\(|-(lt|le|gt|ge)\s|<\s*\$\w*(end|max|limit)", re.I)


def endless(tool, inp):
    cmd = (inp.get("command") or "")[:20_000]
    if not cmd or "noqa: endless-wait" in cmd:
        return False
    if tool == "Monitor":
        # A Monitor has a time limit of its own, unless it is persistent.
        if not inp.get("persistent"):
            return False
    elif tool != "Bash" or not inp.get("run_in_background"):
        return False
    # Quoted text can be a loop too (bash -c '...'), so the whole command is read.
    waits = LOOP.search(cmd) or FOLLOW.search(cmd) or WATCH.search(cmd)
    # `while read` over a finite input ends by itself.
    if waits and not FOLLOW.search(cmd) and not WATCH.search(cmd):
        if all(re.match(r"\s+(IFS=\S*\s+)?read\b", cmd[m.end(2):]) for m in LOOP.finditer(cmd)):
            return False
    if not waits or LIMIT.search(cmd):
        return False
    # A timeout counts when it stands before the wait. Inside the loop it limits only one step.
    t = TIMEOUT.search(cmd)
    return not (t and t.start() <= waits.start())


def main():
    try:
        d = json.load(sys.stdin)
        if endless(d.get("tool_name"), d.get("tool_input") or {}):
            print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": NOTE}}))
    except Exception:  # noqa: BLE001  a note is never worth an error
        pass


if __name__ == "__main__":
    main()
