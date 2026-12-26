---
name: swarm-oracle-review
description: Run iterative oracle + agent hardening loop on any artifact (designs, plans, beads, architecture) until findings converge to near-zero. Combines /swarm-oracle with /swarm-review in alternating rounds. Use for the full hardening cycle, not just a single oracle pass. For oracle-only, use /swarm-oracle. For bead-only hardening, use /swarm-hardening.
triggers:
  - "oracle review"
  - "hardening loop"
  - "iterate until converged"
  - "full review cycle"
argument-hint: "<target: design|plan|beads|architecture> [--rounds N]"
---

<!-- Decision table -->
<!-- | User says | Use | -->
<!-- |-----------|-----| -->
<!-- | "consult oracles" (quick question) | /consult-oracles | -->
<!-- | "validate with oracles" (one pass) | /swarm-oracle | -->
<!-- | "oracle review of this design until converged" | /swarm-oracle-review | -->
<!-- | "harden beads" | /swarm-hardening | -->
<!-- | "full feature pipeline" | /swarm-pipeline (includes oracle phases) | -->
<!-- | "review with 10 agents" | /swarm-agents type=review | -->

# Oracle Review Skill

> **Oracle and review policy (2026-10-28):** GPT-6.3 Astra runs every oracle session
> and every review lane. Each is one bounded Astra run at effort `medium`: one prompt
> of about 60k tokens with the diff and needed excerpts pasted in, run from an empty
> directory with the shell tools off (see `/consult-oracles`, Bounded Astra run). At
> most 4 Astra runs at once. An oracle round on a design or plan also gets one neutral
> Claude Opus 5.6 run at effort `xhigh` (Oystein, 2026-12-22: Opus at very high effort is
> preferred over Fable); see `/swarm-oracle`. Review lanes, bead checks and security
> reviews stay Astra alone. Gemini 4 Neon (PAL `chat`, `gemini-4-neon`) breaks ties when
> Astra and Opus disagree on something that matters. Opus at `xhigh` replaces Astra when
> Codex fails (auth error, rate limit, empty output); Fable is the last fallback.
> Gemini 4 Carbon is the rare fourth ("ultra") oracle, only on request. Why Astra leads:
> the OpenAI accounts ended that week at about 26% to 31% with
> reset credits unused, while four Claude accounts hit 100%. Drop Astra only
> when every routable OpenAI account is past 70% of its week (Oystein, 2026-11-09:
> aiolos fills one account before the next). Use `high` only for
> one high-stakes question, and say why. Lesson from 2026-10-22: high-effort Astra
> reviews on whole repos used up all three OpenAI accounts in about 90 minutes.

Two-part process: (1) oracle consensus validation with FOR/AGAINST stances,
then (2) iterative hardening loop until findings converge to near-zero.

## When to Use

- After design completion (validate UX + architecture)
- After implementation planning (validate feasibility + correctness)
- After bead creation (validate readiness + completeness)
- After architecture decisions (validate scope + approach)
- Any high-stakes decision needing external challenge

## When NOT to Use

- Quick questions or second opinions (use `/consult-oracles`)
- Code review (use `/swarm-review`)
- Simple validation that doesn't need adversarial challenge

## Part 1: Oracle Consensus Validation

### Setup

Run 2 concurrent oracle sessions:
- **Default tier:** two bounded Astra runs (`astra-ask`, effort `medium`, one folder each), one FOR stance, one AGAINST stance, made in a single message. See `/swarm-oracle` Step 2 for the exact command and prompts
- **Opus (design and plan targets):** one neutral Opus 5.6 run at effort `xhigh` (`/consult-oracles`, Opus run) in the same message, with the same prompt and excerpts. Skip it for beads and security targets. See `/swarm-oracle` Step 2
- **Neon tiebreaker:** one `mcp__pal__chat` call with `model: "gemini-4-neon"` and all the oracle answers, when Astra and Opus disagree on something that matters
- **Codex fallback:** two Opus 5.6 runs at effort `xhigh`, one FOR, one AGAINST, in a single message, as the whole debate when Codex fails. Fable only when Opus also fails
- **Alternate route:** PAL MCP `consensus` with 2x GPT-5.5-Pro (FOR + AGAINST) when the structured consensus flow is wanted
- **Cost rules:** give the oracles the change delta, not the whole artifact history, and validate each change once

### Oracle Prompt Template

```
Evaluate the following [ARTIFACT_TYPE] for [FEATURE]:

[ARTIFACT CONTENT or reference to document]

Score 1-10 on:
1. Correctness — Are the technical decisions sound?
2. Completeness — Are there gaps or missing considerations?
3. Consistency — Do parts contradict each other?
4. Feasibility — Can this be implemented as specified?
5. Quality — Does this meet production standards?

For each issue found, provide:
- Severity: CRITICAL / HIGH / MEDIUM / LOW
- Location: Which section/bead/decision
- Problem: What is wrong
- Recommendation: Specific fix

Do NOT say "looks good" without specific evidence.
Report only findings you can support with evidence. Zero findings in a category is a
valid answer; if you report zero, say why zero would be surprising.
```

### Interpreting Results

| Score | Meaning | Action |
|-------|---------|--------|
| 9-10 | Excellent | Proceed, apply minor findings |
| 7-8 | Good with issues | Fix all CRITICAL/HIGH, proceed |
| 5-6 | Significant problems | Fix all issues, re-validate |
| <5 | Fundamental issues | Redesign, then re-validate |

The oracles usually give similar scores. If they differ by more than 2 points,
look into the disagreement, because it usually shows a real ambiguity. When the
split is between Astra and Opus, ask the Neon tiebreaker.

### Apply Corrections

After each oracle round:
1. Compile all findings from both stances
2. Deduplicate (FOR and AGAINST often find same issues from different angles)
3. Prioritize: CRITICAL first, then HIGH
4. Apply fixes to the artifact
5. Document what changed and why

## Part 2: Iterative Hardening Loop

After oracle validation, run hardening rounds until convergence.

### Round Structure

Each round has 3 steps:

**Step A: Review** (6 lenses via `/swarm-review`, each one bounded Astra run, at most 4 at once)
- Each run reviews with a different lens, given the artifact or diff pasted in
- Finds issues, inconsistencies, gaps
- Output: list of findings per lens
- Add an Opus run at `xhigh` for the security lens only when the change is high-stakes

**Step B: Fix**
- Compile all findings
- Apply fixes (6-8 Sonnet agents for large artifacts; fix lanes stay on Claude)
- Each fix validated against the original plan/design

**Step C: Validate Fixes**
- Oracle round on the fixed artifact
- OR one bounded Astra review of just the changes
- Confirm fixes don't introduce new issues

### Convergence Signal

Track issues found per round, split by severity. Count only issues the reviewers
support with evidence, and never set a target count for a round.

| Signal | Action |
|--------|--------|
| Round finds CRITICAL or HIGH issues | Fix them, run another round |
| Round finds zero CRITICAL/HIGH, only MEDIUM/LOW | Fix what is worth fixing, then stop |
| Count of non-trivial issues rises round over round | Check whether fixes caused new problems; the artifact may need redesign |

Stop when a round finds zero CRITICAL/HIGH issues.

### Hardening Agent Prompt Template

```
You are hardening [ARTIFACT] for [FEATURE].
Round {N} of iterative review.

Previous rounds found and fixed:
[SUMMARY OF PRIOR FINDINGS]

Your lens: [SPECIFIC_LENS]

Review the artifact and:
1. Check that prior fixes are correctly applied
2. Find NEW issues not caught in earlier rounds
3. Verify cross-cutting concerns are embedded (not just referenced)
4. Check acceptance criteria are Given/When/Then format
5. Verify file paths exist and are correct
6. Ensure no bead is >3 files (split if needed)

For beads specifically:
- Each bead must be self-contained (implementable without reading other beads)
- Dependencies must form a DAG (no cycles)
- Test beads must reference specific test methods/classes
- Acceptance criteria must be machine-verifiable
```

## Target-Specific Guidance

### Design Validation
Oracle focus: UX soundness, information architecture, interaction model consistency,
accessibility, progressive disclosure balance, terminology.

### Plan Validation
Oracle focus: Feasibility, file-level correctness, dependency ordering, risk coverage,
test strategy completeness, migration safety.

### Bead Validation
Oracle focus: Self-containment, AC specificity, dependency DAG, file path accuracy,
test coverage, priority ordering, cross-cutting embedding.

### Architecture Validation
Oracle focus: Rewrite scope (not too much/little), backward compatibility, migration path,
performance impact, data integrity, rollback strategy.

## Full Hardening Pipeline Example

```
Phase 1: Oracle (2x Astra FOR/AGAINST, plus 1x Opus at xhigh for a design or plan; Neon if they disagree)
  -> Fix CRITICAL/HIGH findings
Phase 2: Lens Review (6 bounded Astra runs, multi-lens)
  -> Fix all findings
Phase 3: Oracle (2x Astra FOR/AGAINST) on fixes
  -> Verify fixes, find remaining issues
Phase 4: Agent Hardening (8 Sonnet, fresh eyes)
  -> Embed cross-cutting, convert ACs, split oversized
Phase 5: Final Correctness (4 Astra verifier runs, then 1 Astra oracle)
  -> Verify everything, fix last issues
  -> If zero CRITICAL/HIGH issues: DONE
  -> If any CRITICAL/HIGH issue: repeat from Phase 3
```

## Key Rules

1. **Always run both FOR and AGAINST** — single-stance misses adversarial findings
2. **Fix before re-validating** — never run a new round on unfixed artifacts
3. **Track convergence** — if issues aren't decreasing, the artifact needs redesign, not more rounds
4. **Validate fixes against plan** — hardening must not drift from the original design intent
5. **Oracle before agents, agents before oracle** — alternate perspectives for best coverage
6. **Check the oracle route before launching.** For Astra, `codex` on PATH and logged in. Opus runs need only the `claude` CLI. For Neon and the PAL route, PAL MCP running (agents silently fall back to self-analysis without it)
