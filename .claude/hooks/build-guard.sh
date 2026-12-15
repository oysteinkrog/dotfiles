#!/usr/bin/env bash
# PreToolUse hook for Bash. Enforces the "Builds" rules in ~/.dotfiles/agents/AGENTS.md.
#
# Blocks (exit 2):
#   build_dir    CARGO_BUILD_BUILD_DIR or `--config build.build-dir=...` set by
#                hand. ~/.cargo/config.toml keeps intermediate files in the
#                workspace target dir; an override brings back one fresh
#                20 to 40 GiB tree per run. Values under ~/.cache/build
#                (localbuild) are allowed.
#   tmp          clone, worktree add or a heavy build in /tmp, which is tmpfs.
#   grove_lane   `git worktree add` from the monorepo to a path outside grove's
#                work_dir (the old ~/lane-wt pattern).
#   bare_systemd_run  `systemd-run` (unit or --scope) that runs a build, Wine,
#                MotionCatalyst or headless-mc.sh without heavy-build or
#                `job submit`/`job run`, so jobd never checks its memory. A
#                wrapper script is read too. Oystein chose block, 2026-11-06.
#
# Warns, without blocking:
#   no_wrapper   a heavy cargo or dotnet command, build.cmd/build.sh or the
#                monorepo's tools/wine/run-tests.sh, that does not run under
#                heavy-build. The warning reaches the agent
#                as additional context. For dotnet it also says that the
#                Roslyn compiler server would escape heavy-build's budget.
#   no_incremental  dotnet build/test/msbuild/publish with --no-incremental or
#                a Rebuild target, wrapped or not: a full rebuild every time.
#   background   heavy-build or an unwrapped heavy build started with
#                run_in_background (tool_input.run_in_background, checked on
#                a real payload 2026-10-20). Claude Code kills background
#                shells when memory runs low, and the build is lost.
#   cpu_pin      taskset, numactl --physcpubind, realtime chrt (-f, -r) or a
#                `while :; do :; done` busy loop. On 2026-10-13 40 pinned busy
#                loops froze the desktop. heavy-build undoes pinning inside its
#                scopes, but not outside them.
#
#   dotnet_dump  `wine ... dotnet-dump ...` (a memory dump of a .NET app under
#                Wine, 4 to 6.6 GiB peak) run outside jobd. Skipped when the
#                command has `job submit`, `job run` or heavy-build, sets
#                SMOKE_DUMP_IN_JOB, or JOBD_JOB_ID is set (in the hook's env or
#                in the command). INVOCATION_ID is NOT used from the hook's own
#                env: Claude itself runs in a systemd unit, so it is always set.
#                Never blocks. Approved by Oystein, 2026-11-10.
#
# Detection lives in build-detect.py, which reuses the shell segmentation in
# grove-worktree-detect.py. Test matrix in build-guard.test.py. Run the tests
# after any change to either file.
#
# Every failure of this hook's own parsing fails OPEN (allows the command).
# To bypass on purpose, append ` # noqa: build-guard` to the command.

set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 0

payload=$(cat) || exit 0
command=$(printf '%s' "$payload" | jq -r '.tool_input.command // ""' 2>/dev/null) || exit 0
cwd=$(printf '%s' "$payload" | jq -r '.cwd // ""' 2>/dev/null) || cwd=
background=$(printf '%s' "$payload" | jq -r 'if .tool_input.run_in_background == true then 1 else 0 end' 2>/dev/null) || background=0

# Cheap pre-filter so most Bash calls never start python.
if ! printf '%s' "$command" | grep -qE 'cargo|dotnet|build\.(cmd|sh)|run-tests\.sh|heavy-build|systemd-run|BUILD_DIR|build-dir|clone|worktree|taskset|numactl|chrt|dotnet-dump|while[[:space:]]+(:|true)'; then
  exit 0
fi
if [[ $command == *"noqa: build-guard"* ]]; then
  exit 0
fi

dump_msg=
if [[ $command == *wine* && $command == *dotnet-dump* \
  && ! $command =~ (^|[^[:alnum:]_-])(job[[:space:]]+(submit|run)|heavy-build)([^[:alnum:]_-]|$) \
  && $command != *SMOKE_DUMP_IN_JOB* && $command != *JOBD_JOB_ID=* \
  && -z ${JOBD_JOB_ID:-} \
  && ! $command =~ ^[[:space:]]*(echo|printf|rg|grep|cat|sed|git|ls|head|tail)[[:space:]] ]]; then
  dump_msg="build-guard: dotnet-dump under Wine can use several GiB. Run it through jobd (job submit --detach, about 7 GiB for a full dump) so the queue counts its memory. This is a warning; the command still runs. To skip this warning on purpose, append \`# noqa: build-guard\`."
fi

out=$(BUILD_GUARD_COMMAND="$command" BUILD_GUARD_CWD="$cwd" BUILD_GUARD_BACKGROUND="$background" \
  timeout 10 python3 "$here/build-detect.py" 2>/dev/null) || exit 0
[[ -n $out || -n $dump_msg ]] || exit 0

block=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "block"' | head -1)
if [[ -n $block ]]; then
  kind=$(printf '%s' "$block" | cut -f2)
  detail=$(printf '%s' "$block" | cut -f3-)
  case $kind in
    build_dir)
      cat >&2 <<EOF
BLOCKED: build dir override.

Command: $detail

Do not set CARGO_BUILD_BUILD_DIR or build.build-dir. ~/.cargo/config.toml keeps
cargo's intermediate files in the workspace's own target dir, so they are
reused and removed with the worktree. An override makes a new 20 to 40 GiB tree.
Setting CARGO_TARGET_DIR is fine; it now moves only the final binaries.

Use instead: heavy-build cargo <subcommand> ...   (see ~/.dotfiles/agents/AGENTS.md, "Builds")
EOF
      ;;
    tmp)
      cat >&2 <<EOF
BLOCKED: clone, worktree or build in /tmp.

Command: $detail

/tmp is tmpfs, so every byte there is RAM. Scratch work goes in /var/tmp/claude/.
For a second checkout of a repo you already have:
  git -C ~/work/<repo> worktree add --detach /var/tmp/claude/<task> <ref>
EOF
      ;;
    grove_lane)
      cat >&2 <<EOF
BLOCKED: monorepo worktree outside grove.

Command: $detail

Worktrees of the monorepo go through grove, so grove can list and remove them:
  grove new --ephemeral --ttl 3d <tag>      (lands in <work_dir>/.scratch/<tag>)
  grove done <tag>                          (when the work is merged)
EOF
      ;;
    bare_systemd_run)
      cat >&2 <<EOF
BLOCKED: systemd-run starts a build or app run outside the job queue.

Command: $detail

A job started by a bare systemd-run skips jobd's memory check, so it can push
the desktop into swap. Run it through the queue instead:
  headless MC:     heavy-build --class app-run -- headless-mc.sh start <name> ...
  other MC or Wine app runs:
                   job submit --class app-run --detach -- <your script or command>
  builds and tests: heavy-build <command>
                   (long ones: job submit --detach -- <command>)
A systemd unit around the queued command is fine, for example
  systemd-run --user --unit=<name> --collect --same-dir heavy-build <command>
See ~/.dotfiles/agents/AGENTS.md, "Builds". If this is deliberate, append # noqa: build-guard.
EOF
      ;;
    *)
      exit 0
      ;;
  esac
  exit 2
fi

msg=
warn=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "warn" && $2 == "no_wrapper"' | head -1 | cut -f3-)
if [[ -n $warn ]]; then
  msg="build-guard: this looks like a heavy build without heavy-build ($warn). Machine rule (~/.dotfiles/agents/AGENTS.md, \"Builds\"): run every cargo build/test/check/clippy, dotnet build/test and tools/wine/run-tests.sh as \`heavy-build <command>\`. It takes the shared build lock, so it may wait. For a build that can wait or take over 10 minutes, do not use a Claude background shell; start it with \`systemd-run --user --unit=<name> --collect --same-dir heavy-build <command>\` and follow it with \`journalctl --user -u <name> -f\`. The command was allowed this time."
  # dotnet run/build/test start a Roslyn compiler server (VBCSCompiler) that
  # outlives the command, and later heavy-build builds can end up using it.
  # On 2026-10-11 one started by an unwrapped `dotnet run` held 12.7 GB and
  # 4.3 cores in a session scope for 22 h.
  if [[ $warn == dotnet* ]]; then
    msg+=" For dotnet this matters more: the compile starts a Roslyn compiler server (VBCSCompiler) in your session's cgroup. It stays alive after the command ends and does compile work outside heavy-build's memory cap and budget. Under heavy-build it runs in the build scope and stops with it."
  fi
fi
noinc=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "warn" && $2 == "no_incremental"' | head -1 | cut -f3-)
if [[ -n $noinc ]]; then
  [[ -n $msg ]] && msg+=" "
  msg+="build-guard: this dotnet command forces a full rebuild ($noinc). --no-incremental or a Rebuild target rebuilds the project and all its dependencies every time, which costs minutes and several GiB per run on this shared machine. Drop it unless an incremental build gave a result you cannot explain. The command was allowed this time."
fi
bg=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "warn" && $2 == "background"' | head -1 | cut -f3-)
if [[ -n $bg ]]; then
  [[ -n $msg ]] && msg+=" "
  msg+="build-guard: this build runs as a Claude background shell (run_in_background). Claude Code kills background shells when memory runs low, and the build and its place in the heavy-build queue are lost. For a build that can wait or take over 10 minutes, start it as a systemd user unit instead: \`systemd-run --user --unit=<name> --collect --same-dir heavy-build <command>\`, then follow it with \`journalctl --user -u <name> -f\` (the journal also records its exit status). The command was allowed this time."
fi
pin=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "warn" && $2 == "cpu_pin"' | head -1 | cut -f3-)
if [[ -n $pin ]]; then
  [[ -n $msg ]] && msg+=" "
  msg+="build-guard: this command uses $pin. Do not pin work to CPUs, give it realtime priority or start busy loops on this desktop. On 2026-10-13 a test started 40 \`while :; do :; done\` loops pinned with taskset to CPUs 30 and 31. They starved the NVIDIA modeset kernel thread and KWin's output thread on those CPUs, and the desktop froze for seconds at a time. Let the scheduler spread the work; to load the CPU in a test, use a short loop that ends on its own, unpinned, under heavy-build. heavy-build sets pinned threads in its scopes back to all CPUs. The command was allowed this time. If this is deliberate, append \`# noqa: build-guard\`."
fi
if [[ -n $dump_msg ]]; then
  [[ -n $msg ]] && msg+=" "
  msg+="$dump_msg"
fi
if [[ -n $msg ]]; then
  jq -cn --arg m "$msg" '{hookSpecificOutput: {hookEventName: "PreToolUse", additionalContext: $m}}' 2>/dev/null || true
fi
exit 0
