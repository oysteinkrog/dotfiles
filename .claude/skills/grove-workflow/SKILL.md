---
name: grove-workflow
version: 1.0.0
description: |
  Understand and work with the grove worktree manager. Use when the user
  references projects, worktrees, switching between projects, or managing
  their mono-repo workflow. Grove manages named git worktrees with tags,
  issue tracking, and terminal tab orchestration.
allowed-tools:
  - Bash
  - Read
  - Grep
  - Glob
---

# Grove Workflow

## What is Grove?

Grove is a git worktree manager for mono-repo development. It wraps `git worktree`
with a registry of named projects, each identified by a short **tag** (e.g. `phonecam`,
`ci-flakes`). Each project is its own worktree directory, letting the user (and agents)
work on multiple branches of the same repo simultaneously.

Paths below that start with `/c/work` are from the WSL1 machine. On the office Linux
desktop the same folders are `~/work/grove` and `~/work/desktop`. The Windows scheduled
task under "Garbage collection" is also WSL1 only.

This is the **rust rewrite** (source: `/c/work/grove`, binary `grove 0.1.x`). It
replaced an older Python script that lived at `~/.dotfiles/bin/grove` — that binary,
its `~/.config/grove/config.json`, and the `dt-`-prefixed directory layout are all
retired. Do not follow docs or memories that reference them.

## Architecture (verified against the installed binary)

- **Binary**: `~/.cargo/bin/grove` (on PATH). Check version: `grove --version`.
- **Global config**: `~/.config/grove/repos.json` — one entry per registered repo:
  `main_repo`, `work_dir`, `dir_prefix`, `upstream_remote`, `fork_remote`,
  `default_base`, `issue_prefix`, optional `launch` block (terminal, shell command).
  A `default_repo` key picks which repo `--repo` defaults to.
- **Per-repo registry**: `<work_dir>/.grove/registry.json` — e.g.
  `/c/work/desktop/.grove/registry.json`. Contains `schema_version` and a `projects`
  map keyed by tag: `path`, `branch`, `base`, `created`, `issue`, `frozen`.
  There is no separate per-repo `config.json`; repo-level settings live in
  `repos.json` alongside the path. (The project README describes a
  `~/.config/grove/<repo>/{registry,config}.json` layout — that does not match
  what the installed 0.1.0 binary actually reads/writes; trust this document and
  `grove repo show <id>` over the README.)
- **Stale files**: the `config.json` and `registry.json` left behind in
  `~/.config/grove/` are stale leftovers. Never read worktree lists
  from them.
- **No shell wrapper is installed for this setup** — `grove cd <tag>` prints the
  path; the fish function wrapping it (`gr`) is optional shell integration, not
  part of grove itself.

## Worktree Layout

```
/c/work/desktop/
  master/              # main repo checkout (registry's main_repo)
  phonecam/             # worktree for "phonecam" project
  ci-flakes/             # worktree for "ci-flakes" project
  ...
```

For the `desktop` repo, `dir_prefix` is empty — tags map directly to
`<work_dir>/<tag>`, no `dt-` prefix. Do not assume a prefix exists; check
`grove repo show <id>` for the repo you're in.

## Command Surface (from `grove --help` and per-command `--help`)

| Command | Purpose |
|---|---|
| `grove new <tag> [--issue N] [--branch B] [--base REF] [--no-fetch] [--ephemeral] [--ttl DUR]` | Create a worktree + branch, register it |
| `grove fork [<src>] <new_tag> [--issue N] [--branch B] [--no-fetch] [--ephemeral] [--ttl DUR]` | Fork an existing project's branch into a new worktree |
| `grove list [--short] [--json] [--no-status]` | List all projects. Agents: do not run (see below) |
| `grove status [<tag>...]` | Detailed git status for one or more tags |
| `grove path <tag>` | Print the worktree path for a tag |
| `grove cd <tag>` | Print the path (for shell `cd` integration) |
| `grove adopt <tag> <path> [--issue N] [--base REF] [--move-dir]` | Import an existing worktree into the registry |
| `grove rename <old> <new> [--no-move]` | Rename a project (moves the directory unless `--no-move`) |
| `grove freeze <tag>` / `grove thaw <tag>` | Exclude/re-include a project in `grove launch` |
| `grove repo {add,list,show,remove,default,path}` | Manage `repos.json` |
| `grove launch [--only TAG] [--dry-run] [--no-claude]` | Open terminal tabs for active projects |
| `grove done [<tag>] [--force] [--keep-local] [--keep-remote]` | Remove a worktree (safety-checked) |

Global flags on every subcommand: `--repo <id>` (override cwd-based repo
detection), `-v`/`-vv`/`-vvv` (verbosity).

`new`/`fork`/`done` all infer their target from the current working directory
when no tag/positional is given, by finding the deepest registered project path
that contains `cwd` (checked via `$GROVE_ORIG_CWD` first, falling back to the
real cwd).

### `grove new` vs `grove fork`

- `grove new TAG` bases the new branch on `<upstream_remote>/<default_base>`
  unless `--base` is given. `--base` rules: a value containing `/` is used
  verbatim; a bare value that looks like a version (`25.3`, `1.0`) becomes
  `<upstream>/stable/<value>`; anything else becomes `<upstream>/<value>`.
- `grove fork [SRC] NEW` takes 1 or 2 positionals. With 2, `SRC` is an existing
  tag and `NEW` branches off `SRC`'s current branch. With 1 positional, `SRC` is
  inferred from cwd the same way `done` infers its target — run `fork` from
  inside the source worktree.
- Both fetch the upstream remote by default before creating the worktree;
  `--no-fetch` skips that.
- `--issue N` sets the branch name to `<issue_prefix>-N-<tag>` (e.g.
  `DESKTOP-1234-phonecam`); `--branch` overrides that entirely and takes
  precedence if both are given. With neither, the branch is just `<tag>`.
- Tag validation: 1–40 chars, no `/` or whitespace.
- `--ephemeral` (either command) redirects the worktree to
  `<work_dir>/.scratch/<tag>` and stamps the registry entry with an
  absolute-UTC `expires_at` (14d default, `--ttl` to override — see
  "For Agents" below for the full contract).

### `grove done` — read this before ever calling it

Verified against `/c/work/grove/src/cli/done.rs`:

- Without `--force`, `done` refuses if the worktree is dirty for **any** reason,
  including **untracked files** — not just modified tracked files. A single
  stray scratch file blocks it.
- Without `--force`, `done` also refuses if the branch has unpushed commits,
  unless the HEAD commit is reachable from some remote branch (e.g. a merged
  PR left in a detached-HEAD state is still considered safe to remove).
- On success, `done` removes the git worktree **and deletes both the local
  branch and the fork-remote branch by default**. Use `--keep-local` to keep
  the local branch, `--keep-remote` to keep the remote branch. There is no
  flag to keep the worktree directory itself — `done` always removes it.
- `--force` bypasses the dirty check and the unpushed-commit check entirely
  and force-removes the worktree regardless of state. **`--force` is
  human-only. Automation and agents must never pass `--force`** — it silently
  discards uncommitted work with no recovery path.
- Deregisters the project from `registry.json` on success.

### Lane delete command

Delete lanes only after 22:00, and only one at a time. Run every delete through
the lock, so the lock stays held for 2 minutes after each lane:

```sh
flock /var/tmp/claude/grove-delete.lock sh -c 'nice -n 19 ionice -c3 grove done <tag> && sleep 120'
```

Reason: back-to-back deletes stall disk IO and froze the desktop on 2026-11-11.
Use this form for `grove done` and for any other lane delete. Never run a bare
`grove done`, and never pass `--force` (see above).

### A removed lane has no way back

On the Linux desktops each newer lane is a btrfs subvolume of its own (older ones are plain
folders), and `artifacts/`,
`BUILD` and `rust/target` can be more subvolumes inside it. Snapshots of `/home` hold
only an empty folder in place of a subvolume. `grove done` checks changed, untracked and
unpushed files, but not files that git ignores. So before you remove a lane, look in
`artifacts/` for anything that exists only there (dumps, recordings, captures, test
results) and copy it out. "It is in the snapshot" is never a reason to delete
something in a lane.

### `grove list`: do not run it in agent context

Do not run `grove list`. Use `grove path <tag>` for one project, or
`git -C <repo>/master worktree list --porcelain` for all of them.

By default `grove list`, `--short` and `--json` scan git status for every project.
On WSL1 that takes 17+ minutes and pins CPU cores. The source
(`/c/work/grove/src/cli/list.rs`) and `grove list --help` say `--no-status` skips
the scan in every output mode. The rule above still holds.

`grove path <tag>` and `grove cd <tag>` are both fast, single-lookup commands
confirmed to work exactly as documented — they print the worktree path with no
status computation.

## Key Conventions

- Branch naming: `<ISSUE_PREFIX>-<issue>-<tag>` when `--issue` is given (e.g.
  `DESKTOP-1234-phonecam`); otherwise just `<tag>`, or an explicit `--branch`.
- Two remotes per repo: `upstream_remote` (company remote, `if` for desktop) and
  `fork_remote` (personal fork, `my` for desktop). `done` deletes the branch on
  `fork_remote`, not `upstream_remote`.
- `grove repo show <id>` and `grove repo list` are fast, read-only ways to check
  a repo's configuration without touching the registry.

## For Agents — mandatory worktree contract

1. **Create worktrees only through grove.** Use `grove new <tag> --issue N`
   (issue-tracked work) or `grove fork [<src>] <tag>` (branching off an existing
   worktree). Both register the worktree in `registry.json` so `grove done` can
   clean it up later. Never run raw `git worktree add` or `git clone` to create a
   new working copy under a grove-managed `work_dir` (e.g. `/c/work/desktop`) —
   an unregistered directory is invisible to `grove list`/`done` and becomes
   exactly the kind of untracked sprawl grove exists to prevent.
2. **Finish with `grove done <tag>`** (through the lock command in "Lane delete command" above, after 22:00), not manual `git worktree remove`. Commit
   or stash everything first — `done` refuses on any dirty state (including
   untracked files) unless you pass `--force`, and **agents must never pass
   `--force`**. If `done` refuses, that is a signal to actually finish or clean
   up the work, not to force past it.
3. **Ephemeral/scratch worktrees go through `grove new --ephemeral` / `grove
   fork --ephemeral`.** This is the mandated path for agent scratch worktrees
   — rebase lanes, probes, throwaway branches — anything that doesn't need to
   outlive the task. Add `--ephemeral` to either command:
   - The worktree lands under `<work_dir>/.scratch/<tag>` instead of
     `<work_dir>/<tag>`, so it's visually and structurally separate from
     durable projects.
   - The registry entry gets an absolute-UTC `expires_at`. Default TTL is
     **14 days** when `--ttl` is omitted; pass `--ttl <DUR>` to override
     (`14d`, `48h`, `30m`, `2w`, `90s` — an integer plus a unit suffix).
   - Expiry is evaluated **lazily** — nothing fires at the expiry instant.
     `grove list` marks ephemerals (⏳ unexpired, ⌛ expired) and adds
     "N ephemeral"/"N expired" to its summary footer; the actual sweep
     happens whenever `grove gc` next runs. A
     machine that's off past expiry just delays collection — it doesn't lose
     the worktree.
   - `grove done <tag>` works on ephemeral worktrees exactly as it does on
     durable ones (dirty/unpushed checks, registry cleanup) — no special
     casing needed.
   - The location itself declares disposability: because `.scratch` entries
     are always safe to delete after TTL (dirty/unpushed checks only, no
     judgment call about intent), `grove gc` can be aggressive there in a way
     it never could be for a bare top-level `work_dir/<tag>`.
4. **Raw scratch clones go under `<work_dir>/.scratch/` or the session
   scratchpad (`/tmp/claude-*`).** The user-level PreToolUse hook
   `grove-worktree-guard.sh` blocks raw `git worktree add`, `git clone` and
   `gh repo clone` that target a grove `work_dir`, and allows those two
   places. Clones under `.scratch/` have no registry entry and no
   `expires_at`, so `grove gc` applies a default TTL from each unregistered
   directory's mtime. For a rare, deliberate bypass, append
   `# noqa: grove-worktree` to the command.
5. Use `grove path <tag>` or `git -C <repo>/master worktree list --porcelain` to
   resolve tags, not guessed directory names. Do not run `grove list` (see above).
6. Don't modify files in another tag's worktree without being asked, and don't
   run `grove done`, `rename`, `freeze`/`thaw`, or `repo remove` against a tag you
   don't own without confirming with the user first — these mutate shared state
   other sessions may depend on.

## Garbage collection (`grove gc`)

`grove gc [--dry-run] [--yes]` audits the work_dir across 8 categories
(stale registry entries, unregistered worktrees, non-worktree dirs, expired
`.scratch` ephemerals, stale harness worktrees, prunable git metadata,
merged-project done-candidates, `.archive` size). `--yes` auto-applies only
the mechanically safe categories (1/4/5/6); unregistered worktrees are
prompt-or-report only and non-worktree dirs are always report-only. Every
destructive path re-checks dirty/unpushed state itself, applies a 48h
liveness guard (mtime, `/proc/*/cwd`), and logs
branch deletions to `.archive/deleted-branches.txt`. A full dry-run over
~90 worktrees takes ~8 minutes of drvfs I/O — schedule away from builds,
and note it compares against local remote-tracking refs (it never fetches).

**Weekly scheduled audit**: Windows Task Scheduler task `grove-gc-weekly`
(Sundays 06:00) runs `wsl.exe -d Ubuntu-24.04 -e bash -lc
/c/users/oystein/.dotfiles/bin/grove-gc-weekly.sh` (the `-d` pin keeps
the task on the distro the grove binary was built for, even if the
default distro changes), which writes
`/c/work/desktop/.grove/gc-report-<date>.txt` and appends one JSON trend
line (worktree/unregistered/.scratch counts, `.archive` size) to
`/c/work/desktop/.grove/gc-history.jsonl`. Report-only; it never deletes.
Manage with `schtasks /Query|/Run|/Delete /TN grove-gc-weekly` (via
`cmd.exe`). Watch the trend line: a rising unregistered count means agents
are bypassing grove again.
