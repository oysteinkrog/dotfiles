---
name: swarm-pipeline
description: Playbook for large-scale AI-assisted feature development. Covers 5 meta-patterns (two-track prioritization, escalating agent teams, oracle integration, convergence detection, fresh-eyes principle) plus full pipeline phases. Use when orchestrating a major feature from UX problem through implementation-ready beads.
triggers:
  - "plan this properly"
  - "design this feature"
  - "feature pipeline"
  - "full design process"
  - "spin up agents and plan this"
  - "orchestrate feature design"
argument-hint: "<feature description or Jira issue>"
---

<!-- Decision table -->
<!-- | User says | Use | -->
<!-- |-----------|-----| -->
<!-- | "spin up 10 agents to research X" | /swarm-agents | -->
<!-- | "validate with oracles" | /swarm-oracle | -->
<!-- | "plan this properly", "do the full pipeline" | /swarm-pipeline | -->
<!-- | "create beads from plan" | /swarm-beads-create | -->
<!-- | "harden these beads" | /swarm-hardening | -->
<!-- | Small fix (1-3 files) | Just implement it | -->

# Feature Pipeline — Large-Scale AI-Assisted Development

Multi-phase pipeline: research → design → oracle → plan → review → beads → harden.
Proven at scale: ~160 Opus + 12 oracle sessions → 80 beads, 271 test cases, zero cycles.

This skill documents 5 meta-patterns that make the pipeline work, plus the full phase
structure. Sub-skills handle individual phases; this skill orchestrates the whole.

## When to Use

- Complex features touching 10+ files across multiple subsystems
- Critical product areas requiring high confidence
- UX or architecture uncertainty needs resolution before coding
- User wants thorough design before implementation

## When NOT to Use

- Simple bug fixes (just fix it)
- Single-file or well-scoped changes (use beads directly)
- Time-sensitive hotfixes
- Features already well-specified with clear file paths

## Scope Decision Tree

```
Feature scope?
├─ Small (1-3 files, clear fix) → Just implement it
├─ Medium (4-10 files, known pattern) → /swarm-beads-create + 6-agent team
└─ Large (10+ files, UX/arch uncertainty) → This playbook
    ├─ Uncertainty mostly in UX? → Start Phase 1
    ├─ UX clear, arch uncertain? → Start Phase 2
    └─ Both clear, just complex? → Start Phase 5
```

---

# META-PATTERNS

## Pattern 1: Two-Track Prioritization

Separate safety/correctness from feature work early. Label every bead after creation:

| Track | Priority | Ships | Content |
|-------|----------|-------|---------|
| A | P0/P1 | First | Data integrity, safety, correctness, bug fixes |
| B | P2 | Second | Architecture, UX improvements, new features |
| C | P3 | Last | Polish, terminology, nice-to-haves |

**When:** After Phase 8 (bead creation). Re-label during hardening as issues surface.
In the proven run, 28 beads were relabeled during hardening.

**Why:** Track A ships independently. If feature stalls, safety improvements are merged.
Track B depends on Track A foundations. Track C is droppable without regression.

**Prompt for labeling:**
```
Review each bead and assign a track:
- Track A (P0/P1): Fixes a bug, prevents data loss, ensures correctness?
- Track B (P2): Improves architecture or adds new UX capability?
- Track C (P3): Polish, terminology, nice-to-have?
If a bead spans tracks, SPLIT it. Data integrity always goes in Track A.
```

**Anti-pattern:** Treating all beads equally → safety fixes blocked by feature work →
entire branch un-mergeable until everything is done.

---

## Pattern 2: Escalating Agent Teams

Scale team size to match uncertainty and facet count, not raw complexity.

### Team Sizing Table

| Size | When | Role Pattern |
|------|------|-------------|
| 1 (Explore) | Targeted research on one subsystem | Single deep dive |
| 4 + 1 (Astra runs) | Final verification | 4 verifiers + 1 oracle |
| 6 | Doc updates, bead creation/rewriting, applying known changes | 1-2 epics per agent |
| 6 (Astra runs) | Review (default) | 1 lens per run, at most 4 at once |
| 8 | Foundry doc updates, bead hardening with specific fixes | 1 doc or 1 slice of beads per agent |
| 10 | Research, design, audit | 1 facet per agent |
| 20 | Deep impl planning (only for large features, 10+ subsystems) | 10 phase + 5 cross-cut + 3 integration + 2 risk |

**Scaling rule:** Match team to facet count. If you can name 10 distinct facets, use 10.
If only 6, use 6. Never pad with redundant roles — produces duplicate findings.

### Escalation Through the Pipeline

```
Phase 1:  10 agents (map code)
Phase 2:  10 agents (map landscape — same size, different abstraction)
Phase 3:  10 agents (design — same size, now proposing solutions)
Phase 4:   2 rounds of 2 Astra + 1 Opus (oracle validation), plus 8 optional doc agents
Phase 5:  20 agents (maximum — deepest planning, most facets), then 2 Astra + 1 Opus (plan oracle)
Phase 6:  6 Astra runs (review, one lens each)
Phase 7:   6 Astra runs (general review, broader roles)
Phase 8:   6 agents (bead creation — 1-2 epics each)
Phase 9:   6→2→8→5 (hardening, varies per round)
```

**Key insight:** Team size VARIES by phase. 20 is the planning maximum, not the default.
Review rounds use 6 Astra runs by default (one per lens). Creation/application uses 6-8.

### Spawning

Review and verify phases are bounded Astra runs, at most 4 at once: follow `/swarm-review`.
Oracle phases follow `/swarm-oracle`. For the other phases, use the built-in `Agent` tool. Send ONE leader message with N `Agent` tool calls so
they run concurrently. Use `run_in_background: true` for long-running teammates and
give each a distinct `name` + shared `team_name`.

```
Agent({ subagent_type: "general-purpose", name: "<facet-slug>",
        team_name: "<feature>", model: "<the model the phase names>",
        run_in_background: true,
        prompt: "<self-contained prompt>" })
```

Each agent prompt MUST include:
1. Explicit file paths to read (actual source, not specs)
2. Structured output format expected
3. An instruction to return findings as text in the final message (the leader commits
   each round's findings)
4. What NOT to do (e.g., "Do NOT propose solutions" for researchers)

---

## Pattern 3: Oracle Integration

Use Astra oracles (`astra-ask` via `/swarm-oracle`, effort `medium`,
one bounded prompt per run) for adversarial review at decision points. Every review
and verify stage also runs as bounded Astra runs (see `/consult-oracles`, Bounded Astra
run; at most 4 at once). An oracle round on a design or plan also gets one neutral
Claude Opus 5.6 run at effort `xhigh` for a second view; review, verify, bead and security
stages stay Astra alone. Gemini 4 Neon (PAL) breaks ties when Astra and Opus disagree. Opus
at `xhigh` replaces Astra when Codex fails; Fable is the last fallback. Implementation and fix-applying agents stay on Claude. Oracles challenge
assumptions; review lanes cover breadth.

### Oracles vs More Agents

| Need | Use | Why |
|------|-----|-----|
| Broader coverage of known concerns | More Astra review lanes | Parallel breadth |
| Challenge assumptions, find blind spots | Astra oracles | Adversarial depth |
| Design tradeoff decisions | Astra oracles | FOR/AGAINST surfaces tension |
| Spec/bead correctness | Astra review lanes first, then oracles | Lanes catch obvious; FOR/AGAINST catches subtle |
| Rewrite scope validation | Astra oracles | Prevents over/under-scoping |
| File-by-file impl details | Opus | Oracles too expensive for mechanical work |

### Oracle Session Structure

Use FOR + AGAINST stances. Two neutral prompts tend to agree blandly with the proposal.

Use `/swarm-oracle`. It runs the FOR and AGAINST stances as two Astra runs (Codex CLI),
and holds the stance prompts, the Opus cross-provider check and the
optional PAL route.

### Oracle Placement

| After Phase | Focus |
|-------------|-------|
| 3 (Design) | UX soundness + arch feasibility |
| 5 (Impl Plan) | Spec completeness + conflicts |
| 8 (Bead Creation) | Bead readiness + cross-cutting |
| 10 (Arch Audit) | Rewrite scope validation |

Do not tell an oracle how many findings or what score to expect. Ask it to report
supported findings, including zero, and to say why zero would be surprising. A score
below 7 means a fundamental rethink. A 9+ with no challenge to the work is suspicious:
check that the oracle actually pushed back.

**Pre-flight:** Before an oracle or review phase, confirm `codex` is on PATH
and logged in. The Opus run needs only the
`claude` CLI, and the Neon tiebreaker needs PAL. If a call fails, use the documented fallback,
name the model that answered, and report the validation as not done if no oracle answered.

---

## Pattern 4: Convergence Detection

Track issue count per review round, split by logic/correctness issues and the rest.
Reviewers report only supported findings, never a target number.

| Round | Type | Character |
|-------|------|-----------|
| 1 | Review (6 Astra runs) | Logic, structure, missing pieces |
| 2 | Oracle (2 Astra) | Deeper: spec contradictions, arch gaps |
| 3 | Fresh-eyes (8, Sonnet, applies fixes) | Format, completeness, cross-cutting |
| 4 | Final (4 Astra verifiers + 1 Astra oracle) | Minor: paths, typos, deps |

### Stop Condition

Round finds zero logic/correctness issues and no CRITICAL/HIGH issues → Done.

### Divergence Signal

If Round N finds MORE issues than Round N-1:
1. Check if Round N-1 fixes introduced new problems
2. Check if review scope expanded (new facets discovered)
3. If neither → run oracle session to identify root cause

### Tracking Template

```markdown
## Convergence Log
| Round | Agents | Issues Found | Logic Issues | Stop? |
|-------|--------|-------------|-------------|-------|
| 1 | 6 Astra runs | 25 | 8 | No |
| 2 | 2 Astra | 5 | 3 | No |
| 3 | 8 Sonnet (fresh) | 10 | 1 | No |
| 4 | 4 + 1 Astra | 3 | 0 | YES |
```

**Why this matters:** Without tracking, you run review rounds "until it feels right."
Convergence tracking gives an objective stop signal.

---

## Pattern 5: Fresh-Eyes Principle

After 2+ review rounds, bring in agents who have NOT seen prior work.

### Why Fresh Eyes Work

Agents that reviewed earlier rounds develop blind spots:
- Accept previously-approved patterns without re-examining
- Habituate to naming inconsistencies
- Assume cross-cutting requirements were embedded (they weren't)
- Skip prose ACs that should be Given/When/Then

### How to Implement

Spawn a NEW team. Do NOT include prior review outputs. Give them ONLY:
1. Current state of beads/plan (the artifact, not its history)
2. Original requirements/constraints
3. A review checklist

```
You are reviewing [BEADS/PLAN] with fresh eyes.
You have NOT seen prior reviews. Do not assume anything was already checked.

Requirements: [ORIGINAL REQUIREMENTS]

Review for:
1. Are acceptance criteria testable (Given/When/Then, not prose)?
2. Are cross-cutting requirements embedded in EACH bead individually?
   (l10n keys, error handling, a11y, logging)
3. Are file paths and class names correct? (verify against actual source)
4. Are dependencies complete and acyclic?
5. Is each bead self-contained for a single agent to implement (1-3 files)?
6. Do any beads have contradictory specifications?

Fix every issue you find. Do NOT assume prior reviewers caught anything.
```

### When in the Pipeline

Fresh-eyes is Round 3 of the hardening loop (Phase 9):
1. Round 1: Review (10 lenses in 6 Astra runs)
2. Round 2: Oracle validation (Astra, adversarial)
3. **Round 3: Fresh-eyes hardening (NEW agents, no history)**
4. Round 4: Final correctness (4 Astra verifiers + 1 Astra oracle)

---

# PIPELINE PHASES (Detailed)

## Phase 1: Research — Code Building Blocks
**Team:** 10 Sonnet via `/swarm-agents` | **Goal:** Map existing code

Prompt per agent (assign one facet):
```
You are researching [FACET] for the [FEATURE] feature.
Read actual source at [FILE PATHS].
Document: what exists, what works, what's broken, interfaces/extension points.
Do NOT propose solutions — just map the territory.
```

Facets: data model, VM layer, UI/XAML, hardware, config, errors, tests,
subsystem interactions, user journeys, performance.

**Output:** The leader merges the 10 reports into one research summary, and checks a claim
against the source when two reports disagree or a later phase depends on it.

## Phase 2: Research — System Landscape
**Team:** 10 Sonnet | **Goal:** Map surrounding architecture + user needs

Same structure as Phase 1 but one abstraction level up. Facets: user journeys,
settings arch, readiness, hardware discovery, data pipeline, error system,
surrounding UI, cognitive load, platform concerns, external integrations.

**Output:** Landscape document, checked like Phase 1 → `foundation/product/features/`.

## Phase 3: Holistic Design
**Team:** 10 Opus | **Goal:** Design every aspect to world-class quality

Each agent designs one aspect, sharing research from Phases 1-2:
info hierarchy, interaction model, progressive disclosure, error/status,
wizard flow, data model, integration, terminology, a11y, VM architecture.

**Output:** Synthesize designs into plan → `foundation/product/features/`.

## Phase 4: Oracle Validation
**Use:** `/swarm-oracle` | **Team:** 2 GPT-6.3 Astra (FOR + AGAINST) plus 1 Opus 5.6 at `xhigh` (neutral); 1 Gemini 4 Neon if Astra and Opus disagree

Two rounds: (1) UX + interaction design, (2) architecture + data model.
Apply corrections before proceeding.

Optionally: 8 Opus agents update foundry docs with design decisions.

## Phase 5: Deep Implementation Planning
**Team:** 20 Opus | **Goal:** File-by-file change specifications

Allocation: 10 per-phase + 5 cross-cutting + 3 integration + 2 risk.
Each agent reads actual source files they reference.

**Output:** 20 implementation plan documents. Then one oracle round on the plan (2 Astra +
1 Opus at `xhigh`): spec completeness and conflicts.

## Phase 6: Multi-Lens Review
**Use:** `/swarm-review` | **Team:** 6 bounded Astra runs, at most 4 at once

Lenses: correctness, conflicts, test coverage, UX fidelity, safety,
performance, localization, architecture, accessibility, feasibility.

**Output:** Compiled findings → fix all issues.

## Phase 7: General Review
**Team:** 6 bounded Astra runs | **Roles:** User POV, tech lead, QA, conflict resolver,
bead advisor, executive summary.

## Phase 8: Bead Creation
**Use:** `/swarm-beads-create` | **Team:** 6 Opus (1-2 epics each)

Each bead: description, Given/When/Then ACs, file paths, test reqs, deps, priority.
Use `br create` + `br dep add`. Target 1-3 files per bead.

## Phase 9: Bead Hardening Loop
**Use:** `/swarm-hardening`, with the bead checklists in `/swarm-beads-quality`

Four rounds with convergence tracking (see Pattern 4):
1. 6 Astra runs: all 10 lenses, grouped as in `/swarm-hardening` Step 1
2. 2 Astra: oracle challenge on readiness
3. Up to 8 Sonnet, one epic or slice each, so no two agents change the same bead: **fresh eyes** (see Pattern 5) — fix specs, embed cross-cutting, GWT
4. 4 Astra verifier runs + 1 Astra oracle: final correctness

## Phase 10: Architecture Audit (Optional)
**Team:** 10 Opus | Read actual source, decide: rewrite | refactor | keep.
Creates new beads for gaps found. Phase 11's oracles validate the rewrite scope.

## Phase 11: Apply + Two-Track Labeling
Without Phase 10, do only the labels here. Apply audit findings → 6 Opus rewrite beads → 2 Astra oracles validate scope.
Apply two-track labels (Pattern 1) to all beads.

## Phase 12: Final Correctness
**Team:** 4 Astra verifier runs + 1 Astra oracle | Verify every bead. Claude fixes remaining issues.

---

# PROMPT TEMPLATES BY ROLE

### Researcher (Phases 1-2)
```
You are researching [FACET] for [FEATURE].
Read: [FILE PATHS — actual source, not specs]
Map: existing code, API surface, state, edge cases.
Output: structured report with file:line references.
Do NOT propose solutions.
```

### Designer (Phase 3)
```
You are designing [ASPECT] for [FEATURE].
Context: [PLAN] | Research: [PHASE 1-2 OUTPUTS]
Optimize: UX quality + code quality + maintainability.
Output: concrete design with rationale for every decision.
Include: component hierarchy, data flow, state transitions, error states.
```

### Implementation Planner (Phase 5)
```
You are planning [PHASE/CROSS-CUT] for [FEATURE].
Plan: [PLAN] | Design: [DESIGN]
Read actual source files. Include file:line in output.
Output: file-by-file change spec. New files, modified files, deleted files.
```

### Reviewer: Multi-Lens (Phase 6-7, one bounded Astra run, artifact pasted in)
```
You are reviewing [ARTIFACT] through the [LENS] lens.
For each issue: severity (blocking/major/minor), location, proposed fix.
Do NOT rubber-stamp. If zero issues, explain why that's surprising.
```

### Bead Creator (Phase 8)
```
You are creating beads for [EPIC].
Plan: [IMPL PLAN] | Reviews: [FINDINGS]
Each bead: title, description, Given/When/Then ACs, file paths (verified),
test reqs, deps, priority. Use br create + br dep add.
Target: 1-3 files per bead. Split if larger.
Do NOT commit. The leader commits the beads of all agents.
```

When all bead creators are done, the leader runs `br sync --flush-only`, `git add .beads/` and
`git commit -m "chore: create beads for [FEATURE]" -- .beads/`. Do the same after the bead changes
of Phases 9, 11 and 12.

### Auditor (Phase 10)
```
You are auditing [SUBSYSTEM] source code.
Read actual source at [FILE PATHS].
For each class: rewrite | refactor | keep. Justify with evidence.
Identify: bugs, design flaws, missing error handling, coupling.
Output: decisions + rationale + new beads needed.
```

---

# ANTI-PATTERNS

| # | Anti-Pattern | Fix |
|---|-------------|-----|
| 1 | Agents design from specs, not code | Every prompt includes file paths to read |
| 2 | Oracle without route verification | Pre-flight check before oracle phases |
| 3 | Redundant reviewer roles | Assign distinct lenses, zero overlap |
| 4 | Stale context in fresh-eyes round | Only current state + original reqs, no history |
| 5 | Beads before oracle validation | Oracle after design, before beads |
| 6 | No convergence tracking | Track issue count per round, stop at zero logic/correctness and zero CRITICAL/HIGH issues |
| 7 | Monolithic beads (5+ files) | Split to 1-3 files during creation |
| 8 | All beads same priority | Two-track labeling after Phase 8 |
| 9 | Round findings never committed | The leader commits each round's findings |
| 10 | Over-scaling teams | Match team size to facet count, 20 is max not default |

---

# EXECUTION CHECKLIST

Before the first phase you run, ask the user for one approval. Show the goal, the planned
phases, the phases you will skip, the number of runs per model and a maximum total. If they already approved
this scope and this maximum, do not ask again.

After that, do not wait between phases. Post a short summary of each phase and go on. Repeat a
phase yourself within the approved maximum, and record why. Skip only an optional phase or one
that the approval left out. In Phase 9, the convergence rules of
the skill you run there decide its rounds, before Pattern 4 above.
Stop and ask only when:

- the work would pass the approved maximum
- a finding changes the goal, the scope or what the product does
- the oracles still disagree after the tiebreak
- a skill you use says to escalate, such as `/swarm-hardening` after 3 full pipeline iterations
  with no convergence
- the next step is irreversible or outward-facing, and the global rules do not already allow it
- the user is still editing the plan or the beads, and the next step is implementation

These stops add to the safety rules in `~/.dotfiles/agents/AGENTS.md` and replace none of them.
While a question is open, continue the work that does not depend on the answer.

```
[ ] Phase 1-2: Research (10+10 agents) → research summary
[ ] Phase 3: Design (10 agents) → design doc
[ ] Phase 4: Oracle (2 rounds: 2 Astra FOR/AGAINST + 1 neutral Opus) → corrections applied
[ ] Phase 5: Impl Planning (20 agents) + oracle round (2 Astra + 1 Opus) → 20 plan docs
[ ] Phase 6-7: Review (6+6 Astra runs) → findings fixed
[ ] Phase 8: Bead Creation (6 agents) → beads with ACs
[ ] Phase 9: Hardening (6→2→8→5, track convergence) → hardened beads
[ ] Phase 10-11: Audit + Apply + Oracle + Two-Track → final beads
[ ] Phase 12: Final Correctness (4 + 1 Astra) → ship-ready backlog
```

## Proven Metrics

| Metric | Value |
|--------|-------|
| Total Opus agents | ~160 |
| Oracle sessions | 12 |
| Final beads | 80 |
| Test cases | 271 |
| Dependency cycles | 0 |
| Oracle findings verified | 20/20 |
| Convergence (issues/round) | 25 → 7 → 10 → 5 |
| Beads relabeled (two-track) | 28 |

## Cost Estimate

| Phase | Agents | Model |
|-------|--------|-------|
| Research (2 rounds) | 20 | Sonnet |
| Design | 10 | Opus |
| Oracle (2 rounds) | 6 | Astra at medium, Opus at xhigh (+ Neon tiebreak) |
| Planning | 20 | Opus |
| Plan oracle (1 round) | 3 | Astra at medium, Opus at xhigh |
| Review (2 rounds) | 12 | Astra |
| Bead creation | 6 | Opus |
| Hardening (4 rounds) | 21 | Astra (review, verify) + Sonnet (fixes) |
| Final pass | 4 + 1 | Astra |
| **Total, Phases 1-9 and 12** | **103** | |
| Optional audit (Phase 10, and Phase 11's rewrites and oracles) | 18 | Opus (16) + Astra (2) |

Phase 4's 8 optional doc agents, repeated rounds, tiebreaks and the extra runs for a review that
must be split come on top. Include them in the
maximum you ask for.

## Artifacts

```
foundation/product/features/
  {feature}-research.md           # Phase 1-2
  {feature}-design.md             # Phase 3
  {feature}-implementation-plan.md  # Phase 5
  {feature}-review-findings.md    # Phase 6-7
.beads/                           # Phase 8-12
```

## Complete Swarm Skill Family

| Skill | Phase | Purpose |
|-------|-------|---------|
| `/swarm-prd` | Pre-pipeline | Generate PRD from feature description |
| `/swarm-pipeline` | Orchestrator | Full research→design→beads pipeline |
| `/swarm-agents` | Any phase | Spin up N parallel research/design/review agents |
| `/swarm-review` | Review | 6 review lenses by default, chosen from 10 |
| `/swarm-oracle` | Validation | FOR/AGAINST Astra oracle consensus |
| `/swarm-oracle-review` | Validation | Combined oracle + hardening loop |
| `/swarm-hardening` | Quality | 4-round iterative hardening, also for beads |
| `/swarm-beads-create` | Bead creation | Convert plans to beads (multi-agent) |
| `/swarm-beads-quality` | Bead QA | Bead checklists for `/swarm-hardening` |
| `/swarm-beads-rewrite` | Bead maintenance | Apply audit findings to beads |
| `/beads-polish` | Bead QA (light) | Single-agent bead review |
| `/swarm-beads-quick` | Bead creation (light) | Single-agent PRD→beads |
| `/swarm-exec` | Implementation | Agent-tool swarm of teammates executing beads |
| `/swarm-exec-status` | Monitoring | Check implementation swarm progress |
| `/consult-oracles` | Any time | Standalone oracle consultation |
