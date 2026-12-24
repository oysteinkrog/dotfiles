---
name: heavy-build
description: >-
  How to run builds and tests on this machine through heavy-build. Use before the
  first build or test in a session (cargo, dotnet, build.sh, build.cmd,
  tools/wine/run-tests.sh, localbuild build, cmake, ninja), before running Wine
  tests or starting a headless MotionCatalyst, when heavy-build waits, refuses or
  exits 75, 76, 77, 124 or 137, when a build must outlive a tool call, when choosing
  HEAVY_BUILD_PRIORITY, when setting up a Wine prefix for a lane, and when writing a
  subagent prompt that builds.
---

# heavy-build

heavy-build admits each build when it fits the machine's memory and CPU budget, runs it
in its own memory-capped systemd scope, and logs it. This skill is the working
procedure. `heavy-build --help` has the full admission rules.

## 1. What to wrap

Wrap every heavy build or test: `cargo build`, `test`, `check`, `clippy` and `doc`;
`dotnet build` and `test`; `build.sh`, `build.cmd`, `tools/wine/run-tests.sh`;
`localbuild build`, cmake and ninja.

```bash
heavy-build cargo test -p mux --lib
```

A script that calls heavy-build for each of its steps must not itself run under
heavy-build. Inside a build scope, a nested heavy-build runs its command straight away,
with no admission and no estimate of its own.

Stress tests, benchmarks and canaries go through heavy-build too, or through
`systemd-run --user --slice=builds.slice -p CPUQuota=800% ...` with a quota that fits the
job. Never use a bare `systemd-run --user`: it puts the job in app.slice next to
Oystein's apps. On 2026-10-22 a bare systemd-run y-cruncher run used 32 threads, pushed
the load to about 700 and made the UI lag. The `systemd-run-slice-guard.sh` hook warns
when a slice is missing.

## 2. Exit codes

| Code | Meaning | What to do |
|---|---|---|
| the command's own | The build ran | Read its output |
| 75 | Not run: waited 72 h without moving up in line (7200 s when heavy-build uses its own queue), or free disk below the floor (`HEAVY_BUILD_REFUSE_GIB` in `~/.config/heavy-build.conf`, 45 GiB since it was lowered from 60). A session may also agree a higher floor with manager-office; keep to it | Do not resubmit at once. Try later or tell the manager session. For low disk, stop and tell Oystein or the manager session, and never delete other sessions' build output |
| 76 | Not run: the same command failed twice in a row, or ended with 75 ten times in a row, within 30 min, and the git tree did not change | Read the last log and change something first. Set `HEAVY_BUILD_ALLOW_RERUN=1` only when the change is outside the tree (prefix, environment) |
| 77 | Not run: your `--wait-timeout` ran out | Decide whether to wait longer. Nothing started |
| 78 | Not run, replaced (jobd only): your session submitted the same command with the same lock key while this one still waited | Nothing. The newer request runs it. Do not retry |
| 124 | Stopped by `HEAVY_BUILD_TIMEOUT` or `HEAVY_BUILD_WINE_ORPHAN=stop` | Read the log. Raise the timeout only with a reason |
| 130 | Cancelled, or stopped from outside. A memory kill can also show as 130: the `jobd:` line at the end of the log gives the reason | If you did not cancel it, read that line. For a memory kill, do as for 137 |
| 137 | OOM kill | Retry once, then tell the manager session |
| 70 | heavy-build was replaced while your build ran | Run it again |

For 75, 76 and 77, read the last `heavy-build:` line and follow it. A command's own exit 75
passes through unchanged, so a 75 with output from the command means that it ran. Never resubmit in a
loop. Never cancel a waiting build to resubmit it: it goes to the back of the line.

## 3. Long builds

On the office desktop, heavy-build hands jobs to jobd. There, use
`job submit --detach -- <cmd>` and `job wait <id>` instead of the wrapper below: the job
runs in its own unit and survives a dead background shell. The `job-system` skill has the
details. The wrapper below is for machines without jobd.

Never run heavy-build as a Claude background shell (`run_in_background`) when the build
can wait in line or take more than 10 minutes. Claude Code kills background shells when
memory runs low, and the build and its place in line are lost.

When your work is about to end (Oystein, 2026-12-14):

- Do not start a background wait loop on a jobd job. The job runs under jobd and outlives
  the session. Hand over the job id instead.
- A subagent that only waits for a build ends its turn and reports the job id.
- Before `session-done` or a final report, stop your own background shells and subagents
  with TaskStop. Leftover background work can keep the space from being killed.

`heavy-build --detach` is planned but not shipped yet. Until it is, start the build as
its own systemd user unit and wait with a `Monitor` until-loop on the exit file:

```bash
d=/var/tmp/claude/<task>/run-$(date +%Y%m%d-%H%M%S); mkdir -p "$d"; echo "$d"
systemd-run --user --unit=hb-<task>-$$ --collect --same-dir --quiet -E PATH -E HOME \
  bash -c 'heavy-build "$@" > "$0.log" 2>&1; echo $? > "$0.exit"' "$d/run" <cmd> <args>
# then wait until <printed dir>/run.exit exists; the build log is <printed dir>/run.log
```

Each run gets a fresh directory, so there is no old exit file to delete. Do not add
`rm -f "$d/run.exit"` back: Claude Code's built-in safety check prompts for an `rm` whose
target is a shell variable, even in bypass mode, and nobody may be there to answer. On
2026-10-27 to 10-29 that prompt held 12 sessions for 821 session-minutes a day, up to
515 minutes at a time. Use the literal printed path in later commands, since shell
variables do not carry over between tool calls.

- Add `-E AgentOutputSuffix` or `-E WINEPREFIX` only when that variable is set. An unset
  one arrives in the unit as an empty string, not as unset.
- To cancel, `systemctl --user stop hb-<task>-<pid>`. A stopped unit writes no exit file.
- Under `systemd-run`, heavy-build cannot find the calling Claude session, so a
  `critical` or `low` priority that comes from your session is lost. A `critical`
  priority that comes from a grove lane still works, because the working directory is
  in the lane.

Tested on 2026-10-20: the unit kept the working directory and PATH, reached the
heavy-build queue and logged its wait lines, and a plain command wrote its exit code
to the exit file.

## 4. The test loop

1. Reproduce the failure with the narrowest filter: one project and
   `--filter FullyQualifiedName~Fixture.Test`.
2. Fix it, then rerun that same filter.
3. When it passes, run the full suite once.

**Wine tests: check that it compiles first.** After a code change, run
`tools/wine/run-tests.sh --build-only <project>` (master only; on a stable branch build the
one project, see section 5), and submit the Wine run when that is green. On 22 to 24
December 2026, 139 of 556 failed Wine runs at the office stopped at the build. They had
waited 91 hours in the queue together. A compile check waited a median of 3 minutes and
ran for 3.

Use `run-tests.sh --no-build` only to rerun tests when no code changed since the last
build (17 s against 111 s for a small fixture). A test that fails sometimes and passes
sometimes is a flaky test. In the monorepo it gets a Jira bug before any rerun (root
`CLAUDE.md`, "Build & Test"). Do not rerun it until it goes green.

## 5. Incremental builds

Never add `--no-incremental`, `-t:Rebuild` or a `clean` step to a normal build. Each one
forces a full rebuild of the project and all its dependencies. Do a clean build once,
and only when an incremental build gives a result you cannot explain.

Never pass `--no-dependencies` to `dotnet build` or `dotnet test` in the monorepo. It
risks stale DLLs. For parallel .NET builds in one checkout, use `AgentOutputSuffix`
(monorepo `docs/dev/recovery.md`).

On Linux, a monorepo build of a `net10.0-windows` project fails with NETSDK1100 unless
`EnableWindowsTargeting` is set. The repo does not set it globally, and
`build.sh build -r win-x64` does not add it either (checked on master, stable/26.2 and
stable/26.1 on 2026-11-18: only `build --target wine` on 26.2 and the publish command on
master set it). Pass `-p:EnableWindowsTargeting=true` to `dotnet build` or `dotnet test`.
A plain whole-solution `dotnet build` on Linux does not work on every branch: without
`-r win-x64` the WPF app projects fail with NETSDK1082, and with `-r` on the `.sln` the
.NET 11 SDK (master, stable/26.2) refuses it with NETSDK1134. `./build.sh build --target
wine` is not a whole-solution build either: it builds only MotionCatalyst.csproj and
UiMcpHost plus their references (79 of 109 projects on master, no test projects, no
MotionCatalyst-cli). The .NET 10 SDK on stable/26.1 refuses `-r` on a `.sln` too
(NETSDK1134, seen 2026-11-18), and a restore does not catch it. So never pass `-r` to a
solution build. Map the changed files to their projects and compile the ones your test runs
did not already build, one project at a time:
`dotnet build <project>.csproj -c Debug -r win-x64 -p:EnableWindowsTargeting=true` (a RID on
a project is fine). `tools/wine/run-tests.sh --build-only` exists on master only; stable/26.2
rejects the option. Three lanes lost runs to this on 2026-11-01 and 11-02, and
three more on 2026-11-18 after waiting up to 58 min in the queue.

## 6. Parallel builds of one tree

Do not start a second build of the same tree while one waits or runs. heavy-build makes
it wait anyway, on the same lock key. Do not build after each small edit when the next
test run builds anyway: `build.cmd test`, `build.sh test` and `run-tests.sh` all build
first. The exception is a Wine test run that has to wait in the queue: check first that it
compiles (section 4).

## 7. Chained steps

Give each build or test step its own heavy-build call. Estimates, the rerun guard and
lock keys all work per command, so `heavy-build sh -c 'cargo build && cargo test'`
hides the second step. `heavy-build bash -c 'cd sub && cargo test'` is one step and is
fine.

## 8. Wine prefixes

- Leave `WINEPREFIX` unset when you run `tools/wine/run-tests.sh`. It then uses its own
  prefix copy per worktree and `AgentOutputSuffix`.
- Never run it in a shell that sourced `wine-env.sh`. That sets the shared prefix, and
  every lane that does so waits on the same lock key.
- For a prefix of your own, name it
  `~/.local/share/wineprefixes/motioncatalyst-tests-<tag>`, and `wine-env.sh` clones it
  from the shared prefix. Or copy it yourself:
  `cp -a --reflink=always ~/.local/share/wineprefixes/motioncatalyst <path>`.
- Never let Wine make a fresh prefix. It lacks the `windows.storage.applicationdata`
  override from `setup-prefix.sh`, and every SQLite test then fails in setup.
- Two lanes never share one prefix.
- A plain `build.sh build --target wine` takes no Wine lock key, since it only compiles
  and copies files and never starts Wine. Chain it with anything that runs Wine, or use
  `build.sh test`, and it waits on the prefix key again.
- **A script that runs Wine or MC on its own prefix must declare it.** heavy-build and
  jobd guess the prefix from the command line and `WINEPREFIX` at submit. They cannot see
  inside a wrapper script (`bash my-run.sh`, `env X=1 bash ...`), so a wrapper with
  `WINEPREFIX` unset gets the shared prefix's lock key (`wine:~/.local/share/wineprefixes/motioncatalyst`)
  and blocks every other job on that key. On 2026-10-30 a low theme job held it for
  over 4 hours while it ran on `motioncatalyst-ui-theme`, and a critical app run waited
  behind it for nothing. Set the prefix the script really uses when you submit:

  ```bash
  HEAVY_BUILD_WINE_PREFIX=$HOME/.local/share/wineprefixes/motioncatalyst-ui-theme \
    heavy-build --class app-run -- bash full_round.sh
  ```

  It wins over every guess, for any class, and works the same with `job submit`. Set it
  before you submit: setting it inside the running script is too late. A job that waits
  on a busy `wine:` key is told to set it. jobd logs `event=key-mismatch` in its
  `events.log` when a running job's Wine processes use another prefix than its key.

Headless MotionCatalyst has its own rules for display, prefix and memory: load the
`headless-app-ui` skill. Start a headless MC through
`heavy-build --class app-run [--ready-file PATH] [--wait-timeout S] -- <cmd>`.
An app run is capped at 8 CPU threads (CPUQuota 800%); to raise it, set
`HEAVY_BUILD_APP_CPU_QUOTA` (in percent, 0 for no cap) in the environment or in
`~/.config/heavy-build.conf`.

For an MC run that does no GPU work, use `job submit --class app-run --est-vram 0 -- <cmd>`.
Never set `CUDA_VISIBLE_DEVICES=-1` for MotionCatalyst under Wine: MC crashes
at startup with it (vkCreateDevice exception 0xc0000005, 2026-11-06). The
`job-system` skill has the VRAM rules.

## 9. Priority

Leave `HEAVY_BUILD_PRIORITY` unset.

- `high` only for a P0 bug or the last local check before a PR, with
  `HEAVY_BUILD_REASON` set. While 2 high builds run, a third high build keeps
  its high place in line but is judged as a normal build: it starts only when
  every normal check passes (memory, cores, pressure level). Its reason then
  ends "so it is judged as a normal build" (since 2026-11-03).
- `low` for builds that can wait.
- `critical` comes from `~/.config/machine/sessions.toml` (a critical session, or a
  grove lane it owns or works in). It cannot be set by hand.
- Order is critical, then high, then normal, then low (critical before high since
  2026-11-05), with two age rules:
  - A critical build that has waited 30 min (`HEAVY_BUILD_CRIT_AGE_SECS`, 1800) goes
    ahead of other critical builds. When it is first in line and does not fit, nothing passes it,
    high builds included, until its cores and job slot are free. While it waits for
    memory, other critical builds that fit may still pass it.
  - A normal or low build that has waited 60 min (the aging slot) goes ahead of other
    normal builds, but stays behind critical ones.

### Lane priority (the manager decides)

When `HEAVY_BUILD_LANE_PRIO=1` is set in `~/.config/heavy-build.conf`, the manager
session sets priority per lane in `~/.config/heavy-build.lanes`. A session does not
have enough information to rank its own build, so:

- A `HEAVY_BUILD_PRIORITY=high` with no rule for your lane runs as normal. heavy-build
  says so once. If the build must go first, ask the manager session for a rule.
- A rule matches a grove lane tag, its grove owner, your session name, or a directory
  glob such as `/var/tmp/claude/cass*`. Critical from `sessions.toml` still beats it.
- A waiting build picks up a new or removed rule within one poll and moves in line.
- Rules are set by Oystein (the Build Queue panel), the manager session or a
  prioritizer agent: `heavy-build-prio list`, `heavy-build-prio set [--by WHO]
  <match> high|normal|low [note]`, `heavy-build-prio clear <match>`. The last writer
  wins; `~/.local/state/heavy-build/lanes.log` records each change. Do not set rules
  for your own builds.
- Each job records who submitted it (`session=` and `agent=` in live.log, history
  column 14). Set `HEAVY_BUILD_AGENT=<your name>` so a subagent's builds carry its name.

## 10. Subagent prompts

A subagent prompt that builds must say "use `heavy-build` and load the `heavy-build`
skill". Do not copy the old `flock ... systemd-run ...` line into prompts.

## 11. Disk after the build

- **Clean up a merged lane's build output.** When a lane or worktree's work has merged,
  its owner deletes that worktree's `target/` (and removes the worktree itself once its
  refs are kept) in the same turn. Keep one warm tree only if it is the next cut, and say
  so to manager-home. On 2026-11-24 126 lane worktrees under `/var/tmp/claude` held
  473 GB of `target/` and free disk on `/` fell to 493 GB. machine-monitor warns once a
  week when `/` is over 85% used and lists the 10 biggest `target/` dirs.

## 12. Where to look

- `heavy-build --help`: the full admission rules, lock keys and environment variables.
- `~/.local/state/heavy-build/live.log`: every admission decision.
- `~/.local/state/heavy-build/history.tsv`: one line per finished build (column 4 is
  wall seconds, not the exit code).
- Limits: up to 6 builds and 28 cores at once. All builds share `builds.slice`, with
  `MemoryHigh=40G` and `MemoryMax=50G` (32G and 42G before 2026-10-23). Each build
  gets its own scope with MemoryHigh 16G to 22G from its estimate (it slows down
  there), MemoryMax twice that but no more than the slice's MemoryMax, and
  MemorySwapMax 8G. An OOM kills only that build.
- Admission uses real use (since 2026-10-22, `HEAVY_BUILD_REAL_USE=1`). The slice-cap
  check takes what builds.slice holds now (memory.current) plus half the memory young
  builds may still take (`HEAVY_BUILD_YOUNG_GROW_PCT`, 50; it was 100 before
  2026-10-23). A build is young for its first 2 min or 70% of its expected wall time,
  whichever is longer. The cores check takes what builds.slice used over the last 30
  to 120 s plus, for each build in its first 2 min, its estimate minus the cores it
  already used in that window, so its CPU is not counted twice (until 2026-10-23 it
  was the full estimate). The memory check expects a running build to take 25% of its
  estimate minus what it holds (`HEAVY_BUILD_TC_PCT=25` in the conf file, 50 before
  2026-10-23). The memory reserve is 5 GiB (`HEAVY_BUILD_MEM_RESERVE_GIB` in `~/.config/heavy-build.conf`,
  6 before). Waits now read like "slice-cap: needs 6.0 GiB; builds.slice uses 19.3
  GiB and running builds may take 4.1 more, of the 40.0 GiB cap" or "cores: needs
  8.0, 22.0 of 28 in use (builds.slice used 12.0 over the last 30 s, plus 10.0 for
  builds that started recently)". `HEAVY_BUILD_REAL_USE=0` in the conf file brings back
  the old rule, which charged every build its full estimate.
- An idle build (under 0.05 cores for 10 min, or Wine without its wineserver) stops
  counting toward the job limit, the cores and the 2-high cap until it uses CPU again.
  A high build idle for 15 min also gets one `event=hung-high` line in live.log with
  its unit and directory, and one note on its stderr (its log, when that is a file).
  Nothing is stopped: check the build, and stop it yourself if it is hung.
- The slice-cap check leaves out page cache the kernel can drop at once (`inactive_file`
  in builds.slice `memory.stat`), and the wait reason then says "(4.0 GiB inactive cache
  not counted)". `HEAVY_BUILD_SLICE_EXCLUDE_INACTIVE_FILE=0` in the conf file counts all
  of memory.current again.
- A command with 2 or more recorded runs is estimated at 1.2 times its own highest peak
  (last 10 runs, at least 1 GiB) when that is below the class p90 or class floor
  (since 2026-10-23, logged as `mem=key-own`). `HEAVY_BUILD_OWN_EST=0` in the conf
  file turns it off.
- A filtered Wine test run whose tests have fewer than 5 runs is estimated from the
  class p75 (logged as `mem=class-p75`, p90 before 2026-10-22). Set
  `HEAVY_BUILD_WINE_FALLBACK_PCT` in the conf file to change it.
- Pressure level: heavy-build reads `~/.local/state/pressure/level` from the
  pressure coordinator. At `slow` it spaces new normal and low builds: one per 30 s
  while MemAvailable is above 16 GiB, one per 120 s at or below. At `pause` it starts
  none. High and critical builds are not held by either level. The live.log reason
  names the free memory and the gap, for example "pressure: level slow, 23.0 GiB free,
  one new build per 30 s". The settings are `HEAVY_BUILD_SLOW_FAST_GAP_SECS`,
  `HEAVY_BUILD_SLOW_FAST_MIN_GIB` and `HEAVY_BUILD_SLOW_GAP_SECS` in
  `~/.config/heavy-build.conf`. A notice hook tells sessions the level before each Bash
  call.
