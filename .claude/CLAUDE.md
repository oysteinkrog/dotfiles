# User-Level Claude Code Instructions

The global rules for every agent harness live in `~/.dotfiles/agents/AGENTS.md`. Codex and
opencode read the same file through links. Edit that file, not this one: this file only imports
it and adds the few notes that apply to Claude Code alone.

@~/.dotfiles/agents/AGENTS.md

@~/.config/agent-machine/AGENTS.md

## Claude Code only

- **AGENTS.md in projects.** The built-in plugin `cc-plugin-agents-md@builtin` reads a repo's
  `AGENTS.md` files. `~/.claude/settings.json` sets its `instructionFiles` option to
  `claude-md-and-agents-md`, so a repo's `AGENTS.md` loads next to its `CLAUDE.md`, and a file
  that is already imported is not read twice. Keep that plugin enabled.
- **Hooks that enforce the rules** (`~/.claude/settings.json`): `plain-language-guard` (writing
  gate), `build-guard` (build dirs, `/tmp`, unwrapped heavy builds), `grove-worktree-guard`
  (monorepo worktrees outside grove), `harness-rules-guard` (bare `bv`, `cass index
  --semantic`), `astra-guard` (unbounded Astra calls) and the `slow-loop-detect` Stop hook.
