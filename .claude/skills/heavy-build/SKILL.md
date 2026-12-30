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
JOBD_JOB_NAME='mux.unit-tests.resize' \
JOBD_JOB_TITLE='Unit tests for the window resize fix' \
JOBD_JOB_ABOUT='Runs the mux library tests on the resize branch. A green run lets the fix merge.' \
JOBD_JOB_SIMPLE='Checks that resizing a window no longer breaks the text.' \
heavy-build cargo test -p mux --lib
```

The four texts tell Oystein what the job is (his rule, 2026-12-29). Write them for every job. The
`job-system` skill, section 2, says what goes in each one. Other examples in this skill leave them out
to stay short.

A script that calls heavy-build for each of its steps must not itself run under
heavy-build. Inside a build scope, a nested heavy-build runs its command straight away,
with no admission and no estimate of its own.

Stress tests, benchmarks and canaries go through heavy-build too. Only a job that stays under
2 GB of memory may instead use `systemd-run --user --slice=builds.slice -p CPUQuota=800% ...`
with a quota that fits the job: jobd does not check its memory. Never use a bare `systemd-run --user`: it puts the job in app.slice next to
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

On both desktops, heavy-build hands jobs to jobd. For a long build, use
`job submit --detach -- <cmd>` and `job wait <id>`: the job runs in its own unit and
survives a dead background shell. The `job-system` skill has the details. Do not wrap a
build in `systemd-run` yourself: jobd then cannot see which session asked, and the job can
lose its project's rank.

Never run heavy-build as a Claude background shell (`run_in_background`) when the build
can wait in line or take more than 10 minutes. Claude Code kills background shells when
memory runs low, and the build and its place in line are lost.

When your work is about to end (Oystein, 2026-12-14):

- Do not start a background wait loop on a jobd job. The job runs under jobd and outlives
  the session. Hand over the job id instead.
- A subagent that only waits for a build ends its turn and reports the job id.
- Before `session-done` or a final report, stop your own background shells and subagents
  with TaskStop. Leftover background work can keep the space from being killed.

Never put a shell variable in the target of an `rm`: Claude Code's safety check then asks,
even in bypass mode, and nobody may be there to answer.

## 4. The test loop

1. Reproduce the failure with the narrowest filter: one project and
   `--filter FullyQualifiedName~Fixture.Test`.
2. Fix it, then rerun that same filter.
3. When it passes, run the full suite once.

**Wine tests: check that it compiles first.** After a code change, run
`tools/wine/run-tests.sh --build-only <project>` (master and stable/26.2; on stable/26.1 build
the one project, see section 5), and submit the Wine run when that is green. On 22 to 24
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
a project is fine). `tools/wine/run-tests.sh --build-only` exists on master and stable/26.2, not on
stable/26.1 (checked 2026-12-26). Three lanes lost runs to a branch without the option on
2026-11-01 and 11-02, and three more on 2026-11-18 after waiting up to 58 min in the queue.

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
`headless-app-ui` skill. Call `headless-mc.sh start` directly: it takes its own `app-run` scope.
Never wrap only `start` in heavy-build, because the outer scope ends when `start` returns and takes
MC with it. For one script that does the start, the work and the stop, use
`heavy-build --class app-run [--ready-file PATH] [--wait-timeout S] -- <script>`.
An app run is capped at 8 CPU threads (CPUQuota 800%); to raise it, set
`HEAVY_BUILD_APP_CPU_QUOTA` (in percent, 0 for no cap) in the environment or in
`~/.config/heavy-build.conf`.

For an MC run that does no GPU work, use `job submit --class app-run --est-vram 0 -- <cmd>`.
Never set `CUDA_VISIBLE_DEVICES=-1` for MotionCatalyst under Wine: MC crashes
at startup with it (vkCreateDevice exception 0xc0000005, 2026-11-06). The
`job-system` skill has the VRAM rules.

## 9. Priority

**Oystein's ranking of his projects decides the order** (`JOBD_RANK_ONLY=live`, on both
desktops since 25 December 2026). jobd finds your job's project from its lane, session,
owner or folder. The project's place on the list gives the level: high, normal or low.

- Leave `HEAVY_BUILD_PRIORITY` unset. You can lower your own job with `low` when it can
  wait. You cannot raise it: `high` and `critical` are ignored.
- High goes before normal, and normal before low. Inside a level, the higher-ranked project
  goes first, and a job with no ranked project goes last.
- A normal or low job that has waited 60 min (the aging slot) goes ahead of other normal
  jobs, whatever its rank.
- While 2 high jobs run, a third high job keeps its place in line but must pass every
  normal check (memory, cores, pressure level).
- `job prio explain <id>` shows a job's project, its level and why. `job project list`
  shows the ranking.
- Only Oystein changes ranks. For work that has no project yet, use `job project propose`:
  it goes on the list without a rank, and he places it.
- When Oystein waits for a job right now, ask manager-office for a desk grant
  (`job-system` skill, section 4).
- The old lane rules (`heavy-build-prio`, `~/.config/heavy-build.lanes`) and
  `priority.toml` do not count while the ranking is live.
- Each job records who submitted it (`session=` and `agent=` in live.log, history
  column 14). Set `HEAVY_BUILD_AGENT=<your name>` so a subagent's builds carry its name.

## 10. Subagent prompts

A subagent prompt that builds must say "use `heavy-build` and load the `heavy-build`
skill". Do not copy the old `flock ... systemd-run ...` line into prompts.

## 11. Disk after the build

- **Clean up a merged lane's build output.** When a lane or worktree's work has merged,
  its owner deletes that worktree's `target/` in the same turn, and removes a plain worktree
  itself once its refs are kept. Remove a grove lane (the monorepo) only with the lane delete
  command in the `grove-workflow` skill: after 22:00, one at a time, through the lock. Keep one
  warm tree only if it is the next cut, and say so to the manager of that desktop
  (manager-office or manager-home). On 2026-11-24 126 lane worktrees under `/var/tmp/claude` held
  473 GB of `target/` and free disk on `/` fell to 493 GB. machine-monitor warns once a
  week when `/` is over 85% used and lists the 10 biggest `target/` dirs.

## 12. Where to look

- `heavy-build --help`: the full admission rules, lock keys and environment variables.
- `~/.local/state/jobd/live.log`: every admission decision.
- `~/.local/state/jobd/history.tsv`: one line per finished job that ran on this machine
  (column 4 is wall seconds, not the exit code). The files with the same names under
  `~/.local/state/heavy-build/` are written only when jobd does not answer.
- Limits: up to 9 builds (16 while Oystein is away) and 28 cores at once. All builds share `builds.slice`, with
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
  was the full estimate). The memory check expects a running build to take half of its
  estimate minus what it holds (`HEAVY_BUILD_TC_PCT=50` in the conf file). The memory reserve is 5 GiB (`HEAVY_BUILD_MEM_RESERVE_GIB` in `~/.config/heavy-build.conf`,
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
  class p95 (`HEAVY_BUILD_WINE_FALLBACK_PCT=95` in the conf file).
- Pressure level: heavy-build reads `~/.local/state/pressure/level` from the
  pressure coordinator. The memory controller spaces new normal and low builds 15, 30
  or 60 s apart, by free memory. At `pause` none start. High and critical builds are not
  held by the level. The reason in live.log names the rule that holds a build. A notice hook tells sessions the level before each Bash
  call.
