---
name: swarm
description: Start and manage an execution swarm of Claude Code teammates that each implement one bead from br, commit to the shared branch and exit. Use when the user says "swarm", "start swarm", "launch swarm", "run swarm", "assign bead X", "run bead X", "start agents" or "spawn agents".
---

# Swarm (Execution)

Start and manage an **execution swarm** — Claude Code teammates implementing beads from
`br` (beads_rust). See "Multi-agent work" in `~/.dotfiles/agents/AGENTS.md` and the
`agent-fungibility` skill for why execution teammates are terminal/fungible (one bead each,
never given a second one).

Each teammate: claims one task → implements one bead → commits to the shared branch →
closes the bead → marks the task completed → exits. The leader spawns replacements as
new tasks become unblocked. The one-bead-then-exit pattern keeps each teammate's
context window clean.

All orchestration uses Claude Code built-ins: `Agent`, `TaskCreate`, `TaskUpdate`,
`TaskList`, `TaskGet`, `TeamCreate`, `TaskStop`. `SendMessage` has three uses here: a stop
signal from the leader, a report of a blocked file, and a question to the leader. Never use it
to give a teammate a second bead or other work.

When `TaskCreate` and `TeamCreate` are not available, skip the task list. The leader
assigns each bead directly by name: it binds `{BEAD_ID}` in the prompt, spawns one
teammate per bead, and spawns the next bead's teammate when a completion notice arrives.

**File coordination is the leader's job.** agent-mail was retired on 2026-11-10, so no
teammate reserves files. The leader gives each running teammate one bead whose files no
other running teammate touches, and chains beads that share a file with `blockedBy` (or
`br dep add`) so they run one after another. Teammates commit with a pathspec.

## When to activate

Activate when the user says:
- "swarm" / "start swarm" / "launch swarm" / "run swarm"
- "assign bead X" / "run bead X"
- "start agents" / "spawn agents"

## Arguments

- `$ARGUMENTS` — optional: agent count (e.g. `4`), bead ID (e.g. `bd-xxx`), or `kill`/`stop`/`status`

## Instructions

### Determine intent from arguments

- No arguments or a number → **start/spawn** a swarm (section A)
- A bead ID (starts with `bd-`) → **assign that single bead** (section B)
- `kill` or `stop` → **stop** the swarm (section C)
- `status` → delegate to `/swarm-status`

### A. Start a swarm

#### 1. Pre-flight

```bash
# Show what's ready
bv -robot-next 2>/dev/null | jq '{id, title, score, unblocks, reasons}'

# Show parallel execution tracks
bv -robot-plan 2>/dev/null | jq '{total_actionable: .plan.total_actionable, total_blocked: .plan.total_blocked, tracks: (.plan.tracks | length), highest_impact: .plan.summary}'
```

#### 2. Choose a team name

Use a fresh, collision-resistant name so stale state from prior runs can't leak in.
Recommended: `<dir>-<branch>-<epoch>`:

```bash
TEAM_NAME="$(basename $(pwd))-$(git branch --show-current | tr / -)-$(date +%s)"
```

Create the team:

```
TeamCreate({ name: TEAM_NAME })
```

If the user wants to **resume** an existing run, first clean stale state (see section D).

#### 3. Seed the bead backlog as tasks

Seed **all open beads in the intended scope** (not just `br ready`) — otherwise the
`blockedBy` graph you wire in step 3c has no downstream tasks to unblock.

```bash
# Write the team name out in full: dcg blocks a redirect into a variable path.
# a) Open beads
br list --status open --limit 0 --json > /var/tmp/claude/<team-name>-beads.json

# b) Open blockers
br blocked --limit 0 --json > /var/tmp/claude/<team-name>-deps.json
```

Without `--limit 0` each command returns at most 50 beads. In the first file the beads are
under `.issues[]`. The second file is a list with an `id` and a `blocked_by` list for each
blocked bead.

Keep only the beads in the intended scope. If a command prints an error or a file is empty,
stop and fix that first: without the blockers, teammates claim beads that are not ready.

Then, for each bead, the leader calls `TaskCreate` and keeps the `bead_id → taskId`
mapping so blockedBy can be translated from bead-space to task-space:

```
# Pseudocode the leader executes:
bead_to_task = {}
for bead in beads:
    t = TaskCreate({
      subject: f"bd-{bead.id}: {bead.title}",
      description: "<teammate prompt from section 4, with {BEAD_ID} bound to this bead>",
      activeForm: f"Implementing bd-{bead.id}",
    })
    bead_to_task[bead.id] = t.id

# c) Wire dependencies — TaskUpdate.addBlockedBy takes TASK IDs, not bead IDs
# blocked_by = {row.id: row.blocked_by} from the deps file; a bead that is not there has no
# open blocker. If a blocker has no task here (for example, it is in progress elsewhere),
# do not seed the bead that waits for it. Tell the user.
for bead in beads:
    blockers = [bead_to_task[dep] for dep in blocked_by.get(bead.id, [])]
    if blockers:
        TaskUpdate({ taskId: bead_to_task[bead.id], addBlockedBy: blockers })

# d) Chain same-file beads
for a, b in pairs_of_beads_sharing_a_file:
    TaskUpdate({ taskId: bead_to_task[b.id], addBlockedBy: [bead_to_task[a.id]] })
```

Put each bead's file list in its task description, so teammates and the leader can
see which files it touches. Step d means no two ready tasks share a file.

Now `TaskList` returns the correct ready-set (tasks with no unresolved blockers),
and downstream tasks become claimable automatically as their predecessors complete.

#### 4. Teammate prompt template

Every teammate gets this prompt shape. Keep compact to preserve teammate context budget.

```
Read CLAUDE.md in the repo root. Follow ALL instructions there.

You are a swarm teammate in team "{TEAM_NAME}". You will implement ONE bead, commit,
close it, mark your task completed, and exit. Do not pick up additional beads — the
leader spawns a fresh replacement teammate for the next one. This keeps your context
window clean (fresh-context property).

## Claim work (atomic)

1. TaskList — find the lowest-ID task with: status=pending, owner=null, blockedBy=[].
   If the leader named a bead for you, take only that task. It must also be pending with
   blockedBy=[], and its owner must be null or you. If not, stop and report.
2. Claim: TaskUpdate({ taskId, owner: "<your-name>", status: "in_progress" }).
3. Verify you won the claim (race guard):
   t = TaskGet({ taskId })
   if t.owner != "<your-name>":
     # Another teammate claimed it first. Start over at step 1.
4. Extract {BEAD_ID} from the task subject ("bd-XXX: <title>").

## Implement the bead

Claim in beads:   br update {BEAD_ID} --status in_progress
Get details:      br show {BEAD_ID} --json 2>/dev/null
Check related:    bv -robot-related {BEAD_ID} 2>/dev/null | jq '.categories'

## File coordination

The leader gave you a bead whose files no other running teammate touches. Edit only
the files the bead names.
1. Before editing, run `git diff --stat -- <your files>`. If a file already has
   uncommitted changes that are not yours, stop and report it to the leader with
   `SendMessage`. Staging only your own hunks does not help: a commit with a pathspec
   takes the whole file from the working tree.
2. There are no file reservations. Commit with a pathspec
   (`git commit -m "..." -- <your files>`). If a file you need is being edited by
   another teammate, stop and report it to the leader with `SendMessage`.

## Rules

1. Read production code first. Understand actual behavior before writing anything.
2. Match existing project conventions (see CLAUDE.md).
3. Test/file folders must mirror source structure.
4. Follow .editorconfig and analyzer rules.
5. Edit only the files your bead names. Never commit changes that are not yours.
6. NEVER `git switch`/`git checkout`/`git branch`/`git reset`/`git rebase` in this
   shared checkout — all teammates share one working tree and index; any branch or
   HEAD change corrupts other teammates' in-flight commits. If an acceptance test needs
   a throwaway branch or a real commit graph, add a detached worktree
   (`git worktree add --detach /var/tmp/claude/scratch-{BEAD_ID} HEAD`), operate there, and
   remove it when the test is done (`git worktree remove /var/tmp/claude/scratch-{BEAD_ID}`).
   In the monorepo use `grove new --ephemeral` instead. A worktree shares its branches with
   the real repo. If the repo must not see the test's history, ask the leader.
   Branch/HEAD restore is LEADER-ONLY.
7. Do not commit `.beads/`. The leader does that for all teammates.

## Steps

1. Read and understand related existing code thoroughly.
2. Check your files for foreign uncommitted changes (see File coordination).
3. Implement according to acceptance criteria. If you run on `sonnet` and the bead needs new
   logic or a design choice, or turns out to be a security fix, stop. Do not close the bead and do not restore or revert
   files, and keep the task claimed in your name. Exit with a final message that says the
   bead needs `opus` and lists any files you changed. The leader takes it from there. This
   is the one exception to the unfinished-task rule below.
4. Commit IMMEDIATELY after writing files (before full test suite). Stage only your
   own files, then commit with the `-- <your files>` pathspec (NOT a bare `git commit`):
     git add <only your new/changed files>
     git commit -m "<area>({BEAD_ID}): short description" -- <your files>
   Parallel teammates share one index; a bare commit sweeps another agent's staged files
   into yours. The `-- <your files>` pathspec makes the commit include ONLY your listed
   paths, whatever else is staged. New/untracked files must still be `git add`-ed first —
   a pathspec commit cannot pick up an unstaged new file (it errors `pathspec did not
   match any file(s) known to git`).
   If git fails on `index.lock`, another teammate is committing. Wait a few seconds
   and retry. Never delete the lock file.
5. Run project checks (tests, linting; see CLAUDE.md) through `heavy-build`, and load
   the `heavy-build` skill first. Iterate on your own failing test with a filter, then
   run the full suite once before you report. For parallel .NET builds in one
   checkout, follow the repo's own guidance (monorepo: `AgentOutputSuffix`,
   `docs/dev/recovery.md`). Never pass `--no-dependencies`: it risks stale DLLs.
6. If checks fail, fix and commit a follow-up with the same pathspec: git add <only your files> && git commit -m "..." -- <your files>. Never amend.
8. Close: br close {BEAD_ID} --reason "<what changed, commit sha>"
9. Mark your task completed: TaskUpdate({ taskId, status: "completed" })
10. Report in your final message: bead id, commit sha(s), files changed, check
    results, and anything you did not do or were unsure about. Then exit.

Do NOT go idle or stop with a claimed task in an unfinished state (no idle-in-progress).
A task is finished ONLY after commit → `br close {BEAD_ID}` → `TaskUpdate({ taskId,
status: "completed" })`. If you cannot finish (blocked, out of budget), run the
"On abort / shutdown" path below and exit so the leader reclaims it. Never go idle with it.

## On abort / shutdown (leader sent a stop signal)

Do NOT mark your task completed unless step 8 (br close) succeeded. Instead:
1. If mid-edit: decide whether the partial work is worth keeping.
   - Keep: finish the write, commit, then follow the completion path above.
   - Not worth keeping, or not finished: leave the edits as they are. Do not run
     `git restore`: it can also remove another teammate's edits in the same file.
2. If you left edits behind, keep the task claimed in your name, so that nobody claims it
   before the leader has dealt with the files. Otherwise release it:
   TaskUpdate({ taskId, owner: null, status: "pending" }).
3. Exit. In your final message, list every file with edits that you did not commit. The
   leader decides what happens to them.
```

Note: `<area>` follows project git conventions (e.g., `test/`, `model/`, `vm/`).

#### 5. Spawn teammates

Send one `Agent` tool call per teammate in a SINGLE leader message so they run
concurrently. **Never** pass `isolation: "worktree"` for execution-swarm teammates.

Why, in one line of evidence: worktree isolation caused silent merge regressions, where a
later merge overwrote an earlier security fix. The measured reversion rate on 2026-03-07 was
16%. All execution teammates work on the same branch and commit directly, each bead small
enough for one atomic commit. Worktree isolation stays fine for read-only research or design
teammates that return findings in their final message, but not for a teammate whose output is
a file the leader must read, because that file lands in the worktree, not the main checkout.

```
Agent({
  subagent_type: "general-purpose",
  name: "swarm-1",
  team_name: TEAM_NAME,
  model: "opus",
  run_in_background: true,
  prompt: "<the template from section 4>"
})
Agent({ ..., name: "swarm-2", ... })
# ... up to $AGENT_COUNT
```

Use `sonnet` only for a mechanical bead: the spec names the files and the exact change, and
the agent writes no new logic (a rename, a moved file, the same edit across a given list).
A clear spec alone does not make a bead mechanical. Security fixes always use `opus`.
For every `sonnet` teammate, replacements included, name the bead in its prompt and pre-set
`owner` on that task (Targeted assignment, below) before you spawn anyone in that batch, so no
other teammate claims it. A `sonnet` teammate hands the bead back when it needs new logic or a design choice, or is a
security fix.
Then check the files it changed, set the task's `owner` to a new `opus` teammate with status
`pending` (skip this without a task list), and spawn that teammate with the bead named in its
prompt. List in that prompt the
changed files that you checked: those edits now belong to the new teammate.

Each teammate without a named bead self-claims the next available task. This is safe only because step 3d
chained same-file beads, so no two claimable tasks share a file. Without a task list,
the leader names the bead in each prompt and picks beads with disjoint files.

**Targeted assignment** (if you want a specific bead to go to a specific teammate):
name the bead in its prompt, and pre-set `owner` on the task before spawning:
`TaskUpdate({ taskId, owner: "swarm-1" })`. Execution teammates are still
fungible: do not use `SendMessage` to give them other work mid-task.

#### 6. Monitor loop

```
TaskList                       # progress + owners + blocked-by
TaskGet({ taskId })            # full detail + teammate comments
```

When a teammate completes and exits, the harness notifies the leader. On each
notification the leader should:
1. Look for newly-unblocked tasks (predecessor just completed → successors now
   claimable).
2. If unclaimed claimable tasks exist AND running teammates < target, spawn
   replacement teammates using the same template.
3. Check for orphaned files: `git status --short | grep '^??'`. Rescue manually.
4. Look for stuck in-progress tasks whose owner is no longer running (see
   `/swarm-status` stuck-task rescue).

After each batch and at the end of the swarm, the leader (and only the leader) commits the
bead state. `br` never commits, so without this the closed beads look open to every other
checkout. Skip it only when the repo ignores `.beads/`.

```bash
br sync --flush-only
git add .beads/
git commit -m "chore: update bead state" -- .beads/
```

Between spawns, wait for the completion notification, then re-check `TaskList`.
Don't busy-poll; the notifications are the primary signal.

#### Known issues

- **Orphaned files**: Teammates may hit context limits before committing. Monitor
  `git status --short` after each batch.
- **Concurrent build locks (MSBuild)**: heavy-build makes builds of one tree wait on
  a lock key. For parallel .NET builds in one checkout, follow the repo's own guidance
  (monorepo: `AgentOutputSuffix`, `docs/dev/recovery.md`). See the `heavy-build` skill.
- **Beads committed but not closed**: Check `git log` for bead IDs and close manually.
- **Task claimed but teammate crashed**: see stuck-task rescue in `/swarm-status`.
- **Unexpected branch switch / rewritten HEAD** (a teammate violated the no-switch
  rule): if `git status`/`git log` shows the shared checkout on the wrong branch or a
  detached/rewritten HEAD, recover LEADER-ONLY — never let a teammate self-heal a branch:
  (a) quiesce: stop every running teammate as in section C, so no new commits land; (b) `git switch <shared-branch>` to restore the intended branch;
  (c) `git cherry-pick <stray-shas>` to replay any commits stranded on the temp branch,
  then delete the temp branch.

#### 7. Report

Tell the user:
- Team name and teammate count
- How many tasks seeded / unblocked / blocked
- Monitor progress: `/swarm-status`
- Stop: `/swarm kill`

---

### B. Assign a single bead

If a swarm is already running in this checkout, stop here: create no task and spawn no second
writer. Its leader adds the bead with steps 3c and 3d, so the dependencies and shared files
are checked first. If you are not that leader, tell them the bead id.

#### 1. Read the bead

```bash
br show $BEAD_ID --json 2>/dev/null
bv -robot-related $BEAD_ID 2>/dev/null | jq '.categories'
```

If not found or already closed, tell the user. Warn if blockers are still open.

#### 2. Ensure team + task exist

```
# Ensure the team exists (idempotent; create if missing)
TeamCreate({ name: TEAM_NAME })

# Look for an existing task for this bead
TaskList
```

If no matching `bd-$BEAD_ID:` task exists, `TaskCreate({ subject: "bd-$BEAD_ID: <title>", description: "<full teammate prompt from A.4 with {BEAD_ID} inlined>" })`.

#### 3. Spawn one teammate

```
Agent({
  subagent_type: "general-purpose",
  name: "swarm-$BEAD_ID",
  team_name: TEAM_NAME,
  model: "<opus, or sonnet for a mechanical bead that is not a security fix>",
  run_in_background: true,
  prompt: "<teammate template from A.4 with {BEAD_ID} already bound>"
})
```

---

### C. Stop the swarm

1. Send each running teammate a stop with `SendMessage({ to: "<its name>", message: "Stop.
   Follow the On abort / shutdown steps in your prompt, then exit." })`. A new `Agent` call does not
   reach it: that starts one more agent. A task goes back to `pending`, NOT completed:
   completed implies the bead was actually closed in `br`.
2. Wait for notifications. If a teammate is truly stuck, use `TaskStop({ task_id: "<its name>" })`.
   That stops it at once, so check `git status` for half-done edits.
3. Run the stuck-task rescue from `/swarm-status` to reset any in-progress tasks whose owner is gone.
4. Commit the bead state (end of A.6).
5. Report open beads:

```bash
bv -robot-next 2>/dev/null | jq '{id, title, unblocks}'
```

---

### D. Resume / clean stale state

If the user wants to reuse an existing team name:

1. `TaskList` — find tasks whose `owner` points to a teammate that is no longer
   running. For each, run the stuck-task rescue from `/swarm-status` (check
   half-done edits by that owner + reset task to `pending`, `owner=null`).
2. Drop completed tasks (`TaskUpdate({ status: "deleted" })`) if they'd pollute
   the next run's `TaskList` output.
3. Optionally re-seed new beads that became ready since the last run.
