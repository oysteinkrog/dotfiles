---
name: swarm-hardening
description: Run the full iterative hardening loop (multi-lens review, oracle consensus, fresh-eyes hardening, final correctness pass) on beads, plans, or code. Each round finds and fixes issues; loop converges when no CRITICAL/HIGH issues remain.
argument-hint: "<target: beads, plan file, or code path> [--max-rounds N] [--skip-oracle]"
---

# Hardening Pipeline

Orchestrate the full review-fix-validate-verify loop that takes artifacts from "draft" to "implementation-ready." Combines `/swarm-review` and `/swarm-oracle` into an iterative pipeline with convergence tracking.

**Models:** every review round and every verifier is a bounded GPT-6.3 Astra run at effort `medium` (one prompt of about 60k tokens with the excerpts pasted in, run from an empty directory with the shell tools off, at most 4 at once; see `/consult-oracles`, Bounded Astra run). If Codex fails, use Opus 5.6 at effort `xhigh`, then Fable, and say so. An Opus 5.6 run at `xhigh` also cross-checks a security lens on a high-stakes change. Agents that apply fixes stay on Claude (Sonnet, Opus for hard fixes).

## When to Use

- After creating beads from a plan (the full hardening treatment)
- Before starting implementation on critical features
- After architecture audits produce rewrites
- Any time "harden this" or "make this bulletproof" is requested

## Pipeline Stages

```
Draft Artifact
     |
     v
[Round 1] Multi-Lens Review (10 lenses in 6 Astra runs) --> Fix issues
     |
     v
[Round 2] Oracle Consensus (2x Astra) --> Fix corrections
     |
     v
[Round 3] Fresh-Eyes Hardening (up to 8 Sonnet agents, one slice each) --> Fix + embed cross-cutting
     |
     v
[Round 4] Final Correctness Pass (4 Astra verifier runs + 1 Astra oracle) --> Verify all fixes
     |
     v
Hardened Artifact (ready for implementation)
```

Each round is optional and can be repeated. The pipeline exits when convergence criteria are met.

For beads, use the checklists in `/swarm-beads-quality` in each round: the review lenses, the
Given/When/Then rules, the cross-cutting section and the final checklist. The rounds, team sizes
and stop rules are the ones in this skill.

## Workflow

### Step 0: Baseline Snapshot

Before starting, make the folder and capture the current state:

```bash
mkdir -p {artifact_dir}
git rev-parse HEAD > {artifact_dir}/baseline-commit.txt
# For beads
br list --status open --limit 0 --json > {artifact_dir}/baseline-beads.json
# For plans
cp {plan_file} {artifact_dir}/baseline-plan.md
# For code
git stash create > {artifact_dir}/baseline-stash.txt
git status --short > {artifact_dir}/baseline-status.txt
```

The stash file holds the id of a commit with the uncommitted changes. It is empty when there are
none. New untracked files are not in that commit: the status file only names them.

Create tracking file:

```bash
echo "# Hardening Pipeline Log" > {artifact_dir}/hardening-log.md
echo "Target: {target}" >> {artifact_dir}/hardening-log.md
echo "Started: $(date -Iseconds)" >> {artifact_dir}/hardening-log.md
```

### Step 1: Multi-Lens Review

Run `/swarm-review` on the target. The first pass covers the 10 lenses of the
standard table in `/swarm-review` (not the Phase 6 list in `/swarm-pipeline`) in 6 grouped runs:

1. Correctness
2. Security
3. Safety and testability
4. Performance
5. Feasibility and dependencies, including contradictions between beads or specs, and whether
   each bead can be built from its own text
6. Accessibility, localization and UX consistency

Ask for separate findings per lens. A lens may answer "not applicable" with a reason, for
example accessibility when the work has no user interface.
This grouping replaces the team sizes in `/swarm-review` for this pass. When the material
does not fit in one prompt of about 60k tokens, split it and repeat the runs for each part.
Then give run 5 one more prompt with the dependency list and a short summary of every part, so
it can find contradictions between parts.

**Input:** Draft artifact
**Output:** `{artifact_dir}/round1-findings.json`

After the runs complete:
1. Compile findings (deduplicated, sorted by severity)
2. Count: `CRITICAL: N, HIGH: N, MEDIUM: N, LOW: N`
3. Apply all CRITICAL and HIGH fixes
4. Log fixes to `hardening-log.md`

**Gate:** If zero CRITICAL/HIGH found, skip to Step 4 (final correctness).

### Step 2: Oracle Consensus

Run `/swarm-oracle` on the (now partially fixed) artifact.

**Focus the oracle on:**
- Decisions made during design (are they sound?)
- Fixes from Round 1 (did they introduce new issues?)
- Cross-cutting concerns (consistency, completeness)

**Input:** Artifact + Round 1 findings + applied fixes
**Output:** `{artifact_dir}/round2-oracle.md`

After oracles complete:
1. Extract corrections (unanimous and contested)
2. Apply unanimous corrections immediately
3. Present contested corrections for judgment (apply or reject with rationale)
4. Log all corrections and decisions to `hardening-log.md`

**Gate:** If oracle score is 9+ AND zero corrections, skip to Step 4.

### Step 3: Fresh-Eyes Hardening

Split the target into slices: one epic of beads, one plan file or one folder of code each. No bead and no file is in two slices, because `br update --description` replaces the whole text and the last writer would win. Spawn one Sonnet agent (`model: "sonnet"`) per slice, up to 8. Each agent covers all 8 focus points below for its slice. They apply fixes, so they stay on Claude. These agents have NOT seen previous round findings, so they review with fresh perspective.

When the whole target is one plan file, split it by section. The agents then return proposed edits, and the leader applies them.

| # | Focus | Instructions |
|---|-------|-------------|
| 1 | **Cross-cutting embedding** | Ensure cross-cutting requirements (logging, error handling, telemetry) are embedded in every bead/plan section that needs them, not just referenced from a central doc |
| 2 | **AC conversion** | Convert all acceptance criteria to Given/When/Then format; flag any that are untestable |
| 3 | **File path verification** | Classify every referenced file path as existing, created by this bead, or created by a dependency; fix any path that is none of these |
| 4 | **Dependency validation** | Check all dependency chains for cycles, missing links, and incorrect ordering |
| 5 | **Scope splitting** | Identify beads/sections that are too large for atomic implementation; propose splits |
| 6 | **Terminology consistency** | Ensure consistent terminology throughout (no mixing "plate"/"device"/"sensor") |
| 7 | **Test coverage mapping** | Verify every AC has a corresponding test bead or test case; create missing test beads |
| 8 | **Integration seams** | Identify where separate beads/sections must integrate; verify interfaces match |

Agent prompt template:

```
You are a hardening agent for this slice: **{SLICE_NAME}**

## Your Task
{ALL_8_FOCUS_POINTS_WITH_INSTRUCTIONS}

## Your Slice
{BEAD_IDS_OR_FILES}

## Whole Target (to read only)
{ARTIFACT_SUMMARY}

## Rules
1. You have NOT seen previous review findings — review independently
2. For each issue: severity, location, issue, fix, evidence
3. Apply fixes directly in your slice where possible (for beads: use `br update`).
   If the leader asked for proposed edits, return them and change nothing
4. Report what you fixed and what needs manual attention
5. Do NOT change anything outside your slice. Report a problem between slices (terms,
   dependencies, interfaces) to the leader in your final message
6. Do NOT commit `.beads/`. The leader does that
```

**Output:** `{artifact_dir}/round3-hardening.json`

After agents complete:
1. Compile changes made and issues flagged
2. Fix the problems between slices yourself
3. Verify changes don't conflict with Round 1/2 fixes
4. Log to `hardening-log.md`
5. For beads, commit the bead state: `br sync --flush-only`, `git add .beads/`, then
   `git commit -m "chore: harden beads" -- .beads/`. Do it again after the fixes of Step 4

### Step 4: Final Correctness Pass

Run 4 bounded Astra verifier runs for a final verification. Each verifier checks a slice of the artifact (e.g., one epic of beads, one section of a plan), pasted into its prompt. Astra cannot read the tree, so paste in the facts it must check too: `test -f` results for each path, `br dep cycles` output. Then run one Astra oracle (see `/swarm-oracle`) for the subtle errors the verifiers miss. Add one Opus 5.6 run at effort `xhigh` (`/consult-oracles`, Opus run) only when the call is contested, the Astra result looks wrong, or Codex fails. Use Fable only when Opus fails too.

Verifier prompt template:

```
You are a final correctness verifier. Your job is to verify, not find new issues.

## Your Slice
{SLICE_DESCRIPTION}

## Verify Each Item Against
1. All acceptance criteria are in Given/When/Then format
2. Every file path exists in the codebase, is created by this item, or is created by a dependency
3. All dependencies are correct and acyclic
4. No contradictions with other items
5. Cross-cutting requirements are embedded (not just referenced)
6. Scope is achievable in a single atomic commit

## Output
For each item, report: PASS or FAIL with reason.
Final count: X PASS, Y FAIL
```

**Output:** `{artifact_dir}/round4-verification.json`

**Convergence criterion:**
- 100% PASS rate: Pipeline complete
- Any FAIL: Fix and re-verify the failed items only (do not re-run full pipeline)

### Step 5: Summary Report

Write `{artifact_dir}/hardening-summary.md`:

```markdown
# Hardening Pipeline Summary

## Target
{what was hardened}

## Rounds Executed
| Round | Issues Found | Issues Fixed | Remaining |
|-------|-------------|-------------|-----------|
| 1. Multi-Lens Review | N | N | 0 |
| 2. Oracle Consensus | N corrections | N applied | 0 |
| 3. Fresh-Eyes Hardening | N | N | 0 |
| 4. Final Correctness | N fail | N fixed | 0 |

## Total Changes Made
- Beads modified: N
- Beads created: N
- Dependencies added: N
- ACs rewritten: N
- File paths corrected: N

## Final State
{artifact count} items, {pass rate}% verified, {oracle score}/10 oracle score
```

## Convergence Rules

Rounds usually find fewer issues as the artifact improves, but no round has a target
count. Reviewers report supported findings, including zero, and say why zero would be
surprising. Stop on the severity gates below:

| Condition | Action |
|-----------|--------|
| Round 1 finds 0 CRITICAL/HIGH | Skip to Round 4 |
| Round 2 oracle score 9+ with 0 corrections | Skip to Round 4 |
| Round 4 is 100% PASS | Pipeline complete |
| Round 4 has failures after fix | Re-verify failed items only (max 2 retries) |
| 3+ full pipeline iterations with no convergence | Stop, escalate to user |

## Partial Runs

Skip stages with flags:

| Flag | Effect |
|------|--------|
| `--skip-oracle` | Skip Round 2 (faster, less validation) |
| `--skip-hardening` | Skip Round 3 (when cross-cutting is already embedded) |
| `--review-only` | Run Round 1 only, report findings without fixing |
| `--verify-only` | Run Round 4 only (after manual fixes) |
| `--max-rounds 2` | Cap total pipeline iterations |

## Architecture Audit Variant

When the target is existing code (not beads/plans), replace the standard lenses with architecture-focused review runs (bounded Astra, the relevant source pasted in):

| # | Agent Focus |
|---|-------------|
| 1 | Model layer quality (encapsulation, invariants, naming) |
| 2 | ViewModel layer quality (reactive patterns, dispose, commands) |
| 3 | Coupling analysis (circular deps, god classes, feature envy) |
| 4 | Error handling paths (exception types, recovery, logging) |
| 5 | Persistence patterns (UnitOfWork usage, lazy loading scope) |
| 6 | Business logic placement (in correct layer? duplicated?) |
| 7 | Test coverage (which code paths are untested?) |
| 8 | Thread safety (UI thread access, async patterns, locks) |
| 9 | Rewrite vs refactor decisions (for each class: keep/refactor/rewrite) |
| 10 | Bead gap analysis (what beads are missing to address findings?) |

Oracle validation for architecture audits should focus on rewrite scope (not too much, not too little) and two-track prioritization (data integrity first, architecture second).

## Example Invocations

```
/swarm-hardening .beads/                    # Full pipeline on all open beads
/swarm-hardening foundation/product/features/sensor-plate-implementation-plan.md
/swarm-hardening --skip-oracle bd-abc,bd-def,bd-ghi
/swarm-hardening --verify-only .beads/       # Just final correctness pass
/swarm-hardening --review-only src/motioncatalyst/ViewModel/Settings/  # Architecture audit mode
```
