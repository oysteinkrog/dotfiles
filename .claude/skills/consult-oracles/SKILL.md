---
name: consult-oracles
description: Consult oracles for expert second opinions. Decision consults (design choices, tricky root causes, "which approach?", plans, research questions) ask two oracles in parallel by default, Claude Opus 5.6 (effort xhigh, `claude -p` with tools off) and GPT-6.3 Astra (Codex CLI, effort medium, one bounded prompt), and Gemini 4 Neon (PAL on Vertex AI, capped at $250 a month) breaks ties when they disagree. Reviews (PR, security, bead or plan verify) stay Astra alone. Neon stands in when Opus or Astra is unavailable for a decision, then Fable. Gemini 4 Carbon is the rare fourth (ultra) oracle, only on request. Use for complex decisions, architecture choices, debugging hard problems, or when user says "consult oracles", "ask the experts", or wants a second opinion.
argument-hint: "[--effort low|medium|high|xhigh|max|ultra] <question>"
context: fork
---

# Consult Oracles Skill

Get expert analysis by consulting AI models. There are two default shapes:

- **Decision consults ask two oracles in parallel:** Claude Opus 5.6 (`claude-opus-5-6`
  at effort `xhigh`) and GPT-6.3 Astra (`gpt-6.3-astra`, Codex CLI at effort `medium`).
  Both get the same short, self-contained brief. A decision consult is a design choice,
  the root cause of a tricky bug, a "which approach?" question, a plan, a research
  question, or anything where a new idea or a second view matters.
- **Reviews use Astra alone:** PR review, security review, bead or plan polish verify.
  Add Gemini 4 Neon to a review only when judging English text or a design matters: docs,
  user-facing text, plain-language reviews, plan or PRD reviews. Never add Neon to a
  security review.

Gemini 4 Neon (`gemini-4-neon`, PAL on Vertex AI) is the **tiebreaker**: ask it when Opus
and Astra disagree on something that matters. In a decision consult it also stands in when
one of them is unavailable. Fable 5.2 is the last fallback.

**Neon is off for now** (checked 2026-12-22: HTTP 403, billing disabled at the budget cap;
manager-tokens expects it back in January 2027). Until a Neon call works again, go straight
to Fable for a tiebreak or a stand-in.

Why Opus 5.6 and Astra (Oystein, 2026-12-22): Opus 5.6 with very high thinking effort is
preferred over Fable. The two come from different providers and reason differently, so
together they find more than one does.

Why reviews go to Astra (Oystein, 2026-10-24, widened to all reviews on 2026-10-28): the
three OpenAI accounts ended the week at about 26% to 31% with reset credits unused,
while four Claude accounts hit 100% and two more passed 90%. The global `AGENTS.md` may
name a period when Claude goes first; it wins while it lasts.

Guard rails for Astra (from 2026-10-22 and 2026-10-24): high-effort Astra reviews on whole
repos used up all three OpenAI accounts in about 90 minutes, and a reading cap written in
the prompt did not hold. So Astra runs at `medium`, gets one bounded prompt of about 60k
tokens with the excerpts pasted in, runs from an empty directory with its shell tools off,
and at most 4 runs go at once. Drop Astra only when every routable OpenAI account is past
70% of its week (Oystein, 2026-11-09: aiolos fills one account before the next).

Neon budget (2026-11-23): Neon is paid per use on Vertex AI, about $0.20 for a typical
40k-token call ($3 in and $15 out per 1M tokens). The "Gemini oracles (Vertex AI)" budget
is $250 a month. At the cap the `gemini-budget-stop` function turns off billing and Neon
calls fail; Fable then breaks ties. Keep Neon briefs bounded like Astra's, and never call
Neon in a loop from an automated pipeline.

## Arguments

`$ARGUMENTS` may start with `--effort <level>` (`low`, `medium`, `high`, `xhigh`, `max`,
`ultra`). It sets the effort of the Astra call; without it Astra runs at `medium`. Opus
always runs at `xhigh`. The user may also say it in words ("consult oracles at high
effort"). Strip the flag before using the rest as the question. Use Astra `high` only for
one high-stakes question, and say why.

## Oracle Hierarchy

| Oracle | How to reach | When to Use |
|--------|--------------|-------------|
| **Opus 5.6 at `xhigh`** (`claude-opus-5-6`) | `claude -p` with tools off (see "Opus run"), or a fresh `Agent` subagent with `model: "opus"` and `effort: "xhigh"` | **Default in every decision consult**, beside Astra. In a review: the fallback when Codex fails, and the cross-check when Astra's reasoning looks wrong |
| **GPT-6.3 Astra** (`gpt-6.3-astra`) | Codex CLI, always the bounded command under "Bounded Astra run". A PreToolUse hook (`astra-guard.py`) blocks Astra with the shell tool on | **Default in every decision consult and every review.** Beside Opus in a decision consult, alone in a review. Not reachable via PAL. Pass the explicit tier ID; do not rely on the bare `gpt-6` alias |
| **Gemini 4 Neon** (`gemini-4-neon`) | `mcp__pal__chat` | **Tiebreaker** when Opus and Astra disagree. Stands in for either one in a decision consult. In reviews only for English text or design, never for security |
| Fable 5.2 (`claude-fable-5-2`) | The Opus run with `--model claude-fable-5-2`, or an `Agent` subagent with `model: "fable"` | Last fallback, when Neon also fails. Flag the substitution |
| **Gemini 4 Carbon** (`gemini-4-carbon`) | `mcp__pal__chat` | Fourth oracle, the "ultra" option. Only when Oystein asks for it. $2 in and $10 out per 1M tokens, but long thinking at `max` makes each call large |
| `gemini-4-argon` | `mcp__pal__chat` | Only when a Neon or Carbon call fails on the model itself. Flag the substitution |
| `gpt-5.5-pro` | `mcp__pal__chat` | When PAL's structured flow (consensus, continuations) is wanted and a GPT view is needed |
| `gpt-6.2-sol` / `gpt-6.1-terra` | Codex CLI | Rarely; a faster GPT probe (Sol for code, Terra for images and computer use) |

**Rules:**
1. **Decision consults ask Opus and Astra in parallel**, with the same self-contained
   brief, in one message. If they agree, act.
2. **Reviews use Astra alone**, one bounded run at `medium`.
3. **Neon breaks ties.** When Opus and Astra disagree on something that matters, send Neon
   the brief and both answers in one short call. Do not add it just because a decision is
   high-stakes.
4. **Fallbacks for a decision:** if the Codex call fails (Codex missing, path not trusted,
   auth error, rate limit, empty output after a real attempt) or the Opus call fails,
   consult Neon in its place. If Neon fails too (auth, budget cap, model error), use Fable.
   **For a review:** if Codex fails, use Opus at `xhigh`, then Fable. Name the model that
   answered. Do not silently downgrade.
5. **Gemini 4 Carbon** only when Oystein asks for it.
6. Anthropic (Opus, Fable), OpenAI (Astra through Codex) and Google (Gemini through PAL)
   are approved providers, so proprietary code can go to these oracles without asking
   first. Any other provider reached through PAL still needs approval.
7. **Keep the cost rules.** Short briefs. Paste the needed excerpts in; do not let an
   oracle explore the repo. Review only the change delta. One review per change: a
   backport or cherry-pick with the same `git patch-id --stable` as an already reviewed
   commit gets no second review.

## When to Use

- Complex architectural decisions
- Debugging difficult problems
- Performance optimization strategies
- Security analysis
- When user says "consult oracles", "ask the experts", "get expert opinion"
- When you need validation of your approach

## How to Consult

Build one prompt file of about 60k tokens at most: the brief (see Question Formulation),
the diff, and the file excerpts the oracles need, pasted in with their paths and line
numbers. Put it in a new folder per consult that holds nothing else, and write that path
out in full. dcg blocks a redirect to a path that starts with a variable.

### Decision consult: Opus and Astra in parallel

One message with two Bash calls on the same `prompt.md`: the Opus run and the bounded
Astra run. Read both answers before you decide.

### Opus run

A fresh process with no tools gives an independent read, not an echo of your session:

```bash
cd /var/tmp/claude/astra/<task>-<n> && timeout 900 claude -p --model claude-opus-5-6 \
  --effort xhigh --tools "" --strict-mcp-config < prompt.md > opus.md
```

- `--effort xhigh` is required. It is the reason Opus is preferred over Fable.
- `--strict-mcp-config` is required. A `claude -p` call without it loaded 437k tokens of
  connector text on 2026-12-22. With it, the fixed part was 26k tokens and a short
  question cost $0.21 (measured the same day).
- `--tools ""` is required: with tools on, the run acts with your account's rights.
- An empty `opus.md` means the run failed: use the fallback.
- A subagent works too: `Agent` with `subagent_type: "general-purpose"`, `model: "opus"`,
  `effort: "xhigh"`, and a prompt that starts "You are acting as an independent expert
  oracle. Do not assume any context beyond this prompt. Answer from this prompt only; do
  not open files."

### Bounded Astra run

```bash
cd /var/tmp/claude/astra/<task>-<n> && timeout 900 codex exec -m gpt-6.3-astra \
  -c model_reasoning_effort=medium --disable shell_tool --disable unified_exec \
  --disable code_mode_host --skip-git-repo-check -o out.md - < prompt.md 2>/dev/null
```

- Replace `medium` only when the `--effort` flag says so (see Arguments).
- `- < prompt.md` feeds the prompt on stdin. Without a stdin source `codex exec` blocks
  forever on "Reading additional input from stdin" and looks like a slow model.
- `--disable shell_tool --disable unified_exec --disable code_mode_host` turns off file
  reading. All three are needed: with only the first two, Astra still runs shell commands
  through the JavaScript tool (`tools.exec_command`). On 2026-10-30 one review that way
  made 12 such calls and read 433k. A reading cap written in the prompt does not hold: on
  2026-10-24 reviewers told to stop at about 40 reads ran 100 to 756 each.
- `--skip-git-repo-check` is required outside a git repo root. Without it `codex exec`
  refuses to start.
- `2>/dev/null` drops Codex's stderr noise. Drop it only to debug a run that returned
  nothing.
- `-o <file>` captures the final message; read the file instead of parsing stdout. An
  empty file after exit 0 means the run failed: use the fallback.
- If Codex says the model "is not supported" for the account, run the same command with
  `gpt-6.2-astra`.
- At most 4 Astra runs at once. Background them with Claude Code's own
  `run_in_background`, not `nohup ... &`.

An answer that cites no excerpt was given too little. Add the missing excerpt and rerun;
do not turn file reading back on. Follow the `/codex` skill for prompting discipline and
exec liveness pitfalls.

Astra effort guide:

- `low`: a cheap sanity read only.
- `medium`: the default for every Astra run.
- `high`: a high-stakes single question, with the reason stated.
- `xhigh` / `max`: only when Oystein asks for it. A high-effort review used most of the
  OpenAI weekly room on 2026-10-22.
- `ultra`: fans out subagents and burns plan quota fast. Only when Oystein asks for it and
  the question splits into independent sub-analyses.

### Gemini 4 Neon and Carbon (PAL)

For a tiebreak, the prompt holds the brief, both answers labelled, and the point they
disagree on. Paste everything in and do not ask Neon to read files.

```
mcp__pal__chat with:
- prompt: "<the brief, both answers, the disputed point>"
- model: "gemini-4-neon"
- working_directory_absolute_path: "<repository root>"
- thinking_mode: "max"
```

PAL sends Gemini calls through Vertex AI (Cloud project `gen-lang-client-0138044607`,
billed after use) with Application Default Credentials. If a call fails with an auth or
reauthentication error, ask Oystein to run `gcloud auth application-default login` (the
old AI Studio key has no prepaid credit and returns 402; set up 2026-11-20).

Gemini 4 models read 1M tokens of input. Neon writes at most 64K tokens per reply, Carbon
and Argon 32K (from the Gemini models API, 2026-11-20). For a long review, ask for
findings only, not rewritten files. If `mcp__pal__chat` is missing, PAL is not registered
in this session: run `claude mcp list` and see the PAL section of the dotfiles README.

### Consensus (Multiple PAL Models)

When the user explicitly wants a structured multi-model debate, `mcp__pal__consensus`
works for the PAL-reachable models (GPT-5.5, Gemini 4 Neon and Carbon). Opus, Fable and
Astra are not PAL-reachable; run them with their own calls and synthesize all the answers
together:

```
mcp__pal__consensus with:
- step: "<the question/problem to analyze>"
- models: [
    {"model": "gpt-5.5-pro", "stance": "neutral"},
    {"model": "gemini-4-neon", "stance": "neutral"}
  ]
- step_number: 1
- total_steps: 3
- next_step_required: true
- findings: "<your initial analysis>"
```

## Question Formulation

For best results, structure your question:

```
Context: <brief background on the problem>

Current situation: <what's happening now>

Question: <specific question to answer>

Constraints:
- <constraint 1>
- <constraint 2>

Please analyze and provide:
1. Your assessment of the situation
2. Recommended approach
3. Potential risks or concerns
4. Alternative approaches to consider
```

The prompt must be fully self-contained: every oracle starts with zero session context and
no tools. State any decisions already made. For a review, give the change delta (the
diff), not the whole module.

## Handling Responses

### Astra Alone (reviews)

Trust Astra's review unless:
- The reasoning seems flawed or looks wrong
- Important constraints were missed
- The answer contradicts well-established patterns
- The answer cites none of the pasted excerpts

If one of these holds, send the same brief to Opus at `xhigh` as a cross-check.

### Opus and Astra (decision consults)

When they agree, that convergence is strong evidence. Act on it.
When they disagree on something that matters, do NOT silently pick one:
- Weigh concrete evidence (references, reproducible reasoning) over confidence
- Do not favour Opus because you are Claude too
- Ask Neon to break the tie: the brief, both answers and the point in dispute
- If Neon does not settle it, consider a rebuttal round
  (`codex exec resume <session-id> "<rebuttal>"` keeps Astra's context, and the session id
  is in the run header; PAL's `continuation_id` keeps Neon's), then take it to Oystein if
  they still disagree
- A difference in emphasis that does not change the decision is not a disagreement. Note
  it and act

### Synthesis Template (Decision Consult)

```
## Oracle Consultation Results

### Opus 5.6 Analysis (at xhigh)
<summary of Opus response>

### GPT-6.3 Astra Analysis (name the effort, e.g. at medium)
<summary of Astra response>

### Gemini 4 Neon Tiebreak (only if they disagreed)
<summary of Neon response>

### Decision
<recommendation, grounded in whichever reasoning held up>

<If the oracles disagreed>
Disagreement: Opus suggested <X>, Astra suggested <Y>.
Resolution: <which was chosen, Neon's view, and the evidence that decided it>.
```

## Example Use Cases

### Architecture Decision (Opus and Astra)
```
prompt.md (the same file goes to both):
  "Independent expert oracle. Should we use WebSockets or SSE for our
   monitoring dashboard? Context: ~1000 concurrent users, 500ms update interval,
   must work through proxies. Excerpts below: src/dashboard/server.rs:1-180 and
   src/dashboard/client.ts:1-120. Provide assessment, recommendation, risks,
   alternatives."
Single message: the Opus run at xhigh and the bounded Astra run at medium.
If they disagree on the choice, ask Neon with both answers.
```

### Security Review (Astra alone)
```
User: /consult-oracles Is this token check in <file:lines> bypassable?

One bounded Astra run at medium, excerpts pasted in. No Neon.
If Astra's reasoning looks wrong, send the same brief to Opus as a cross-check.
```

## Safety Notes

- Verify recommendations against project constraints
- Document which recommendation was chosen and why, including which oracles ran and at what
  effort
- Never report an oracle result you did not actually get. A failed call means fall back and
  say so, not fill in the answer yourself

## Related Skills
- `/codex`: Codex CLI mechanics: prompting, models, exec liveness, sandbox rules
- `/swarm-oracle`: FOR/AGAINST oracle consensus (pipeline-integrated version)
- `/swarm-oracle-review`: Iterative oracle + agent hardening loop
- `/swarm-review`: Multi-lens review with 6 lanes by default (at most 4 at once), chosen from 10 lenses (different from oracle consultation)
