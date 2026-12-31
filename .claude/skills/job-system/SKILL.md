---
name: job-system
description: How builds and tests run through jobd, the job queue that replaced heavy-build's own queue on the office and home desktops, and how to run a job on another machine with `job run --on`. Use before a build or test that must outlive a tool call (`job submit --detach`), when a job waits, exits 75, 76, 77 or 124, when you need the queue or a job's log, when `job ping` fails, and before running anything on the home desktop or the lab PC (trd-lab-pc, formerly Hawk) as a worker.
---

# job-system (jobd and jobw)

On the office desktop, jobd runs every build and test. `heavy-build` still is
the command you call: with `HEAVY_BUILD_BACKEND=jobd` set (it is, for every
agent shell on this machine, in `~/.claude/settings.local.json`), heavy-build
hands the command to jobd. So the `heavy-build` skill still applies: what to
wrap, exit codes, priority, Wine prefixes, the test loop.

jobd uses heavy-build's admission rules, priorities and lanes file, and gives
the job the same build environment and memory limits. Each job runs as its own
unit, `job-<attempt>.service`, in `builds.slice`.

jobd runs on both desktops (home since 2026-10-29). Each sends routed jobs to
the other one: the office to `home`, home to `office` (`JOBD_PEER`). Home cannot
reach the lab PC, which is on the office LAN.

Code and design: `~/projects/job-system` (README.md has the full command table).

## 1. Normal builds and tests

```bash
heavy-build cargo test -p mux --lib
```

Nothing changes for you. If jobd does not answer, heavy-build prints one
warning line and uses its own queue, so a build never fails because jobd is
down.

A build that does not go through `heavy-build` or `job submit` runs outside
jobd: no memory check before it starts, no limits, and jobd cannot see it. A
`codex exec` sandbox is one such case: a build or test it runs for you (cargo,
dotnet, nvcc) is outside jobd. On
2026-12-16 an nvcc build in a Codex sandbox used 12 GB outside the queue. Tell
Codex to call `heavy-build` for builds and tests, or run the build yourself.

Give a real memory estimate for a big job. One job that uses 3 to 5 times its
estimate (seen three times on 2026-12-16: 5.7 GB declared, 23 GB used) holds
the whole desktop at a pressure pause for 20 to 30 minutes. Since 2026-12-16,
jobd on the office writes a note in the job's log and sends an inbox note to
your session (copy to manager-office) when a job passes 2 times its estimate
and is at least 4 GiB over it. Nothing is stopped. When you get one, pass the
real peak next time with `--est MEM_GIB,CORES,WALL_S`.

## 2. Long builds: `job submit --detach`

**Name and describe every job** (Oystein, 2026-12-29; live on both desktops since 2026-12-30). They
are for one screen that shows him all machines, so write for a reader who knows nothing about your lane:

```bash
job submit --detach --name photo-tool.render.new-room \
  --title 'Renders 40 pictures of the new test room' \
  --about 'Makes the pictures that the camera test needs. The old room had too little light, so this set decides whether we keep the new lamp positions. Takes about 30 minutes.' \
  --simple 'Draws pictures of a made-up room, to check that the light is good.' \
  -- ./render.sh
```

- `--name` is `project.what.detail`: who sent it and what it does. Never `bash`, `test` or a bare
  issue number.
- `--title` is one sentence. `--about` says what, why and what the result decides. `--simple` says the
  same in plain words, for someone new to the subject.
- With `heavy-build`, set `JOBD_JOB_NAME`, `JOBD_JOB_TITLE`, `JOBD_JOB_ABOUT` and `JOBD_JOB_SIMPLE`
  in front of the command. The job itself does not see them, so a job that submits other jobs must
  name each of them.
- Forgot it, or the job changed? `job describe <id> --name ... --title ...` works while the job waits
  or runs. Never cancel a job to name it.
- A job without them still runs. It gets an automatic name and prints a warning.
- Other people and agents can read the texts: no keys, no names of customers, athletes or staff, and no
  security details. Use single quotes, so that the shell runs nothing inside the text.

This replaces the `systemd-run ... heavy-build` wrapper in the heavy-build
skill. The job runs in its own unit, so a Claude background shell that dies
does not stop it.

```bash
# After a code change, first: tools/wine/run-tests.sh --build-only <project> (heavy-build skill, section 4)
job submit --detach -- tools/wine/run-tests.sh SwingCatalyst.Test.Unit.Core
# prints: <request id> <log file> <exit file>
job wait <request id>     # follow the output; returns the job's exit code
```

**After a detached submit, end the turn or do other work. Do not poll.** The
`job-wake` hook (`~/.claude/hooks/job-wake.py`) watches the exit file and wakes
the session when the job ends, with the exit code, the `jobd:` footer and, on
failure, the last 20 log lines. It needs `job submit --detach` in its own
foreground Bash call (not `run_in_background`), one job per call; it wakes at
the first failure and gives up after 3 h. The wake always goes to the main
session: a subagent that submits gets no wake itself, so a subagent should
return the job id and let its parent wait. Plain `claude -p` gets no wake;
there, use `job wait <id>`. Run `job submit` from the directory the build needs, as with
heavy-build. `--class app-run`, `--ready-file` and `--wait-timeout` work as in
heavy-build. A wrapper script that runs Wine or MC on its own prefix must
declare it with `HEAVY_BUILD_WINE_PREFIX=<prefix path>` in the submit environment, or
it takes the shared prefix's lock key and blocks other Wine jobs (heavy-build skill,
section 8).

**Holding an app run (headless MC) for work you do from another shell.** The
job-wake hook wakes you only when a job *ends*. It never tells you a job has
*started*, and a hold job does not end until you finish with it. So:

- Submit with `--ready-file`. jobd writes that file (with `admitted=`, `unit=`
  and `jobd_request=` lines) the moment it starts the job, and removes an old
  one at submit.
- In the same turn, wait for it in a background until-loop, then carry on:

  ```bash
  R=/var/tmp/claude/<task>/started
  job submit --detach --class app-run --ready-file "$R" -- ./hold.sh
  # then, as its own Bash call with run_in_background:
  until [ -s "$R" ]; do sleep 5; done; cat "$R"
  ```

- Never end the turn waiting for a start wake. None comes, so the job holds an
  app slot and its memory with nobody using it (2026-11-24: ca025841 sat idle for about
  30 min while a kpp high job waited for an app slot).
- A plain subagent cannot be woken by any hook. It must keep the until-loop in
  its own turn, or return the request id and the ready-file path to its parent.
- End the hold as soon as the work is done (your script's own stop file, or
  `job cancel <id>`). jobd stops counting an app run toward the app-slot limit
  after 20 min under 0.25 cores (`event=app-uncap`), but it never stops the
  job: about a third of app runs that sat idle for 10 min got busy again.

**Waiting on a job when your work is about to end** (Oystein, 2026-12-14: wait loops left
behind by finished sessions blocked the kill of their spaces):

- Do not start a background wait loop on a jobd job (an until-loop on its `.exit` file,
  `job wait`, `job status`) when your work is about to end. The job runs under jobd and
  outlives the session, so the loop adds nothing. Hand over the job id instead.
- A subagent that only waits for a job ends its turn and reports the job id. Its parent
  or the job's owner follows it up.
- Before `session-done` or a final report, stop your own background shells, Monitors and
  subagents with TaskStop. `session-done` lists the ones still running (`claude-bg`) and
  refuses while real work runs.

## 3. Killed clients

If a `job submit` client is killed (SIGKILL, a dead tool call) while its job
waits, the job keeps its place in line. Run the same command again from the
same directory: it attaches to the waiting job instead of starting a second
one. A client stopped with SIGTERM or Ctrl-C cancels its job (exit 130).

## 4. Commands

| Command | What it does |
|---|---|
| `job submit [--detach] -- CMD` | Queue CMD and wait for it (or return at once with `--detach`) |
| `job describe ID --name N --title T --about A --simple S` | Add or change the name and description of a waiting or running job |
| `job wait ID` | Follow a request and return its exit code |
| `job cancel ID` | Cancel your own waiting or running request (exit 130) |
| `job queue` | Waiting and running requests, as JSON |
| `job estimate ID GIB` | Operator only: set a waiting job's memory estimate when a class estimate blocks the queue. It keeps its place |
| `job ping` | Exit 0 if jobd answers within 3 s, else 69 |
| `job report [--hours N]` | Faults, lost jobs and jobs run twice in the last N hours (exit 1 if any) |
| `job status [home\|trd-lab-pc]` | A worker's memory, load, frozen state and running jobs |

Cancel only your own requests. Exit codes are heavy-build's: 75 not run (gave
up waiting, or jobd went away while it waited), 76 rerun guard, 77
`--wait-timeout`, 124 the run-time limit (`HEAVY_BUILD_TIMEOUT`; a wine-run-tests
job stops at the machine's `HEAVY_BUILD_WINE_TIMEOUT`, 3600 s here, and a higher
`HEAVY_BUILD_TIMEOUT` is ignored and logged as `event=env-ignored`; there is no
`--timeout` flag, so split a long Wine source build into its own job), 130 cancelled. jobd adds 78
replaced: your session submitted the same argv with the same lock key while
this job still waited, so the newer request runs it. Do not retry on 78.
A caller that retries on exit 75 must cap its own retries and wait between them: the rerun guard is not there to stop it.

A job estimated at 10 s or less (`wall=` in its submit line) and 2 GiB or less is
interactive: it skips the line and starts at once while fewer than 3 such jobs run, its
lock key is free, the pressure level is `normal` and memory allows. For a command of class
`other` or `wine-script`, the time must come from its own earlier runs or from `--est`.
The `JOBD_INTERACTIVE_*` settings are in the README.

### GPU memory (VRAM)

jobd charges each job the VRAM its command used before (the 90th percentile of
its past runs). A job that starts must leave 4 GiB of VRAM free for the
desktop. Tell jobd what your job needs:

- A job that does not use the GPU: pass `--est-vram 0` to `job submit`. It is
  then charged no VRAM. For a job that is not MotionCatalyst,
  `CUDA_VISIBLE_DEVICES=-1` does the same.
- **Wine tests are the exception:** for a Wine test run (class `wine-run-tests`,
  also a wrapper script that runs `tools/wine/run-tests.sh`), `--est-vram 0`
  alone is not used: jobd charges it at least 1 GiB, because Wine opens the
  NVIDIA driver unless the tests use software Vulkan, and jobd cannot see what a
  wrapper script sets inside itself. It is charged nothing only when you call
  `tools/wine/run-tests.sh` directly, with `--est-vram 0` and the lavapipe
  CPU-only marker in the environment you submit from. The job's `vram-floor`
  wait reason lists the marker's variables; the full rules are in
  `lavapipe_only()` in `jobd/estimate.py`.
  To run Wine tests that need no real GPU while ComfyUI or another program holds
  the card, submit them like this:

  ```sh
  env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/lvp_icd.json \
    __GLX_VENDOR_LIBRARY_NAME=mesa \
    __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json \
    job submit --est-vram 0 -- tools/wine/run-tests.sh <args>
  ```

  All 1,432 recorded runs with this marker used 0 MiB of VRAM (2026-12-23).
  Without it, 1,776 of 2,332 opened the NVIDIA driver. Do not use it for tests
  of CUDA, of GPU speed or of what the NVIDIA driver draws.
- **MotionCatalyst under Wine: never set `CUDA_VISIBLE_DEVICES=-1`.** MC
  crashes at startup with it (vkCreateDevice exception 0xc0000005, seen
  2026-11-06). For an MC run that does no GPU work, use `--est-vram 0`.
- A GPU job that knows its need: `--est-vram <GiB>`, for example
  `job submit --class app-run --est-vram 6 -- <cmd>`. jobd charges that value
  in place of the history. If an earlier run of the same command declared the
  same or less and used more, jobd charges that run's real peak instead.
  `events.log` shows `event=vram-peak declared_gib= peak_gib= over=1` when a
  run used more than it declared.
- A GPU timing run that must have the GPU to itself (since 2026-12-17):
  `job submit --gpu-alone --est-vram <GiB> --est MEM,CORES,WALL -- <cmd>`. Office
  only, never routed; `--est-vram` above 0 is required; wall at most 1800 s (exit
  124 past it). One at a time. It starts only when no running job holds VRAM and
  no outside program holds 256 MiB or more (the desktop and ytring.service do not
  count). After 5 minutes of waiting on jobd's own GPU jobs, new VRAM jobs stop
  starting until it has run. That holding ends 30 minutes after the job became first in line
  (since 28 December 2026), and all gpu-alone jobs together hold for at most 2 hours a day. After
  that, the job waits until no VRAM job runs. While it runs, VRAM
  jobs wait with a `gpu-alone:` reason. At most
  4 h of gpu-alone time per day (`job report` shows today's total). Events:
  `event=gpu-alone-start` (with `wait_secs`, `drain_secs`) and `gpu-alone-end`.
  `JOBD_GPU_ALONE=0` turns it off (new submits are refused).

**When Oystein is waiting for a job right now**, ask manager-office for a desk grant
(SendMessage to `manager-office`). Say what Oystein is waiting for, the job id, and its
memory, cores, time and VRAM. Only manager-office gives grants (`job grant`). A grant
allows 3 desk jobs for a set time, and cancelled desk jobs count against it. Submit each
one with `job submit --desk --est MEM,CORES,WALL -- CMD`. Desk jobs skip the queue
order, but jobd still checks memory and the VRAM floor. Do not ask for a desk grant or a
high rule for work nobody is waiting on. Too many high jobs only reorders the queue.

## 5. Logs

| File | Contents |
|---|---|
| `~/.local/state/jobd/logs/<id>.log` | The job's own output |
| `~/.local/state/jobd/live.log` | Admission decisions, in heavy-build's live.log format |
| `~/.local/state/jobd/events.log` | Submits, starts, ends, jobd restarts, errors, slow passes |
| `~/.local/state/jobd/history.tsv` | One row per finished job (heavy-build's 14 columns) |

## 6. Jobs jobd sends to another machine

jobd sends some waiting tests and checks to another machine on its own: to `mizar` and
the other pool hosts, and to the home desktop. `job check` must accept the tree.

- **Pool hosts:** `cargo check`, `clippy` and `test`, and only for the repos on jobd's list. A
  normal or low job can go at once. High and critical jobs never go to a pool host.
- **mizar** also takes some pytest runs and, since 27 December 2026, `dotnet build` and
  `dotnet test` of the monorepo. A build with `-o`, `--output`, `--no-restore` or a publish
  stays at the office.
  jobd's line "dotnet-build is not routed now" is about the home desktop, not mizar.
  A `dotnet build` in a tree that holds output of earlier builds (`artifacts/`,
  `src/motioncatalyst/BUILD/`) stays at the office too, so use a tree without that output for a
  compile check. The DLLs stay on mizar.
  **Do not start `job run --on mizar` by hand.** Such a run checks no memory limit, and jobd's
  own limit for the hours does not see it. On 27 December 2026 two jobs used 14.0 GiB together that way, while the
  limit for our jobs was 10 GiB. If a job can run only there, ask the job-system agent for a time.
- **Home:** `cargo test`, `check`, `clippy` or `nextest`, `dotnet test`, `dotnet build` as a
  compile check, or `tools/wine/run-tests.sh`, without `--no-build`. A job first waits 60 s at
  the office, a high job 120 s. Wine and dotnet jobs go only while Oystein is away.

**A green Wine run on mizar never replaces the Wine job in CI.** Videos, photos and most data files
are left out of the tree there, and the tests that need them are skipped: 56 of 166 in the run of
27 December 2026. Read how many tests were skipped, not only the exit code. Since 28 December 2026,
17:07, jobd may send a normal or low `tools/wine/run-tests.sh` job of some monorepo test projects
to mizar (the list is `PROJECTS` in `jobd/wine_rule.py`), one at a time and not at night. A failed one runs again at the
office, and that run counts. Set `JOB_LOCAL=1` to keep yours at the office.
Use it only when the job needs files, a Wine folder, the card or a timing at the office.

**Only the log and the exit code come back,** and the `.trx` files of a direct `dotnet test`.
Everything else that the job writes stays on the other machine: a Wine run's reports in
`artifacts/wine-tests/`, pictures, DLLs and `target/`. The files in your folder are then from
an older run. Read the result from the log, or set `JOB_LOCAL=1` when you need the files.
Use it only when the job needs files, a Wine folder, the card or a timing at the office.

To keep a job at the office, set `JOB_LOCAL=1` in its environment.
Use it only when the job needs files, a Wine folder, the card or a timing at the office.
A pinned job waits here also while another machine stands idle. If the other machine cannot
take a job, it goes back in line at the office. A failed `cargo test` or `dotnet test` on a pool
host counts at once (since 27 December 2026) when the runner names the failed tests, the same
test project passed on that host before, and nothing in the log points at the host. Any other
failed test there runs once more at the office, and that run gives the result. To run a failed
test at the office yourself, set `JOB_LOCAL=1 HEAVY_BUILD_ALLOW_RERUN=1`. `events.log` marks a routed start with
`worker=<machine>`, and `live.log` says why a job stays (`route=skip reason=`).

## 7. Running a job on another machine yourself

`job run --on home -- CMD` sends the current git tree to a worker, runs CMD
there and brings back the log. `job check DIR` says first whether the tree can
move.

### Long jobs on the home desktop

jobd never moves scripts, renders, exports or GPU work by itself. Send such a job to home when it runs longer than 10
minutes, needs 8 GiB or less, uses only public or self-generated data, and nobody
waits for it:

```bash
mkdir /var/tmp/claude/<task>-1
systemd-run --user --collect --quiet --same-dir --unit=home-send-<task> \
  --slice=background.slice -p MemoryMax=1G -E PATH -E HOME -E HEAVY_BUILD_SESSION=<your session> \
  bash -c 'job run --on home --when-away --when-away-timeout 1800 --mem 4 --cores 4 --wall 3600 --artifact out -- ./run.sh > /var/tmp/claude/<task>-1/home.log 2>&1; echo $? > /var/tmp/claude/<task>-1/home.exit'
# then wait until /var/tmp/claude/<task>-1/home.exit exists
```

- **Write every path out in full,** with no variable in it. dcg stops a redirect into a path like `"$0.log"`
  (`redirect-truncate-dynamic-path`). Use a new folder for each send (`-2`, `-3`), so an old `home.exit` never
  looks like the new one. Run the `mkdir` in a call of its own.
- **Why its own unit:** the sender only waits and copies files, so it must not stand in the office line. Under
  `job submit` one stood 60th there while home had free memory (2026-12-22). This form is only for
  `job run --on home --when-away`: home itself checks that Oystein is away, its memory and its own queue.
  Never start the work itself this way.
- **At most 2 senders at a time per session.** To stop one: `systemctl --user stop home-send-<task>`.
- **Folder:** it must be a git repo with at least one commit. For a loose scratch folder, make a small one with
  only the files the job needs. Files that git ignores are not sent.
- **Paths:** the job sees only that folder. An absolute path to another folder on the
  office desktop does not exist on home. Tools and Python packages must be on home too.
- **Results:** only the log and each `--artifact PATH` come back.
- **Estimates:** give `--mem`, `--cores` and `--wall` as you expect them on home.
- **When Oystein comes back, or a job of home's own waits,** the job stops and later starts
  again from the beginning. Split long work into parts, or save checkpoints.
- **Exit 75 or 77:** nothing ran. 75 means home refused the job, for example for too
  little memory; 77 means the timeout ran out. The log has the reason. Run the job on the
  office desktop. Do not send it to home again in a loop.
- **Many equal parts:** send some to home and run the rest at the office at the same time.

### Rules, all hard

- jobd picks the pool host (mizar or another one). For anything there other than the
  jobs in section 6, ask manager-rigs first. The state of each pool host is in the Life repo,
  `setup/pool-rd-rules.md`.
- Workers: `home` and `office` (the desktops, each the other's worker) and
  `trd-lab-pc` (the lab PC, renamed from Hawk on 2026-11-05; `hawk` still works as
  an alias for now). rigel and vega are not approved.
- **`trd-lab-pc` (trd-pc-1-lab) gets no golf recordings for now** (manager-security,
  2026-12-29, until it lifts this). From the office, `job run --on trd-lab-pc` sends a monorepo
  checkout without every `testdata/` folder, take, video, data file, model and key. The output says how
  many files were left out. Such a run is no full test result: when the command ends with 0, `job run`
  ends with 79. For a full result use `trd-lab-pc2`. From the home desktop it still refuses such a tree
  (exit 75, nothing is sent). Every job there needs manager-rigs' yes per request.
- Golf takes: jobs on `trd-lab-pc2` (trd-pc-2-lowend) may read
  everything committed under the monorepo's `testdata/`, takes and pictures included
  (Oystein, 2026-12-14 and 2026-12-22). The home desktop may hold the golf test takes
  committed under the monorepo's `testdata/` too (Oystein, 2026-12-24). Takes from
  anywhere else, such as the STORAGE disk or `/var/tmp/sc-analysis-corpus`, and athlete
  data stay off every worker. The one exception is a few takes for a speed run on a
  test PC, under `C:\LabQa\<task>`, deleted when the runs end (Oystein, 2026-12-03).
- Test PCs (`trd-lab-pc` and `trd-lab-pc2`): use them as soon as you need them, at
  any hour, without asking Oystein (Oystein, 2026-12-02). Book the slot in Laben
  first. Never run during someone else's Laben booking (`job status trd-lab-pc`
  shows it; never pass `--force`), and never overlap someone's testing.
- Reserve as little as possible (Oystein, 2026-12-25; AGENTS.md, "Reserve machines for as
  short as possible"). `job run --on` a test PC books `--wall` plus 5 minutes in
  Laben, at most 60, or 15 minutes without `--wall`. Pass `--wall` with your measured run
  time, or `--hold MIN` for another length. The booking grows by itself while the job runs. jobd starts nothing in the
  15 minutes before and after a booking, so put bookings back to back.
- Home: its guard holds jobs back while the machine is busy (`frozen` in
  `job status home`). That is normal; do not work around it.
- Forward environment variables with `-e NAME`, never a secret.

## 8. When something is wrong

- `job ping` exits 69: `systemctl --user status jobd`. It is an enabled user
  unit (`~/.dotfiles/.config/systemd/user/jobd.service`). Restarting it is
  safe: running jobs carry on and jobd adopts them. Do not stop it to "clear"
  the queue.
- A job waits long: read its last line in `~/.local/state/jobd/live.log`; the
  reason uses heavy-build's wording.
- Tell the job-system session (with SendMessage) about a
  fault, with the request id.
