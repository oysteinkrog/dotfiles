# Machine notes for work under ~

Machine-level notes for work under `~`. The global rules for every harness, including
multi-agent orchestration, secrets and the writing contract, are in `~/.dotfiles/agents/AGENTS.md`.
Codex and opencode read it through links, and `~/.claude/CLAUDE.md` imports it.

## Grove worktree manager

`grove` manages git worktrees for a mono-repo workflow, each worktree a "project" with a
short tag. This is the rust build: binary `~/.cargo/bin/grove`, source `~/projects/grove`,
on both machines.
Never read worktree lists from the stale files in `~/.config/grove/`; `grove-workflow`
names the live config and registry paths.

- **Load `grove-workflow` before any worktree work.** It holds every command, the flags and
  the traps.
- **Never run `grove list` in agent context.** It works out git status per project and takes
  17+ minutes on WSL1. Use `git -C <repo>/master worktree list --porcelain` instead.
- Shortcuts: `gr <tag>` is `grove cd <tag>`; bare `gr` is `grove list --short`.

## Consulting oracles (Claude Code)

This section is for Claude Code. If you are Codex, you are Astra: give your own answer and
do not call `codex exec`. If you need a second opinion, ask Claude with `claude -p`.

**GPT-6.2 Astra is the primary oracle**, reached through the Codex CLI. Consult it first for
second opinions, design validation, hard debugging and architecture review. One Astra call is
a complete consultation.

- **Fable is the secondary oracle.** Add a Fable consultation on the same question when the
  decision is high-stakes or hard to reverse, when Astra's answer looks thin, or when Oystein
  asks for a second opinion. Present both views clearly labelled and call out disagreements.
- **Fallback order when the Codex call fails**, whatever the reason: Fable subagent, then
  Opus subagent. Say which one answered. Never downgrade silently.
- **Gemini 4 Neon is the third oracle**, reached through PAL with `mcp__pal__chat` and
  `model: "gemini-4-neon"`. Add it for high-stakes decisions, or as a tie-breaker when
  Astra and Fable disagree. **Gemini 4 Carbon** (`model: "gemini-4-carbon"`) is a rare
  fourth oracle, only when the other three disagree on a high-stakes call. If a Gemini
  call fails, use `gemini-4-argon` and say so.
- **Codex and PAL calls leave the machine.** The confidentiality rule in the global file
  applies. OpenAI and Google are both approved there.
- **Load `consult-oracles`** for the exact invocation and its known failure modes.

## Python

All Python work uses uv for packages, ruff for lint and format, ty for type checking. After
editing `.py` files run `ruff check --fix && ruff format && ty check`. Load `/py-uv`,
`/py-ruff` and `/py-ty` for details.

A PostToolUse hook (`~/.claude/hooks/python-lint-hook.sh`) runs the same three checks after
each Write or Edit of a `.py` file in a git repo and reports what it finds. It only reports
and never rewrites the file. A fix between two steps of an edit could delete an import you
have not used yet, or change text that the next Edit expects. So still run the fixing
command yourself when the edit is done.

## X/Twitter bookmarks

Bookmarks are archived locally in `~/.ft-bookmarks/` and searched with the `ft` CLI. **Load
`/fieldtheory`** before searching, browsing or syncing. `ft-sync.timer` syncs once an hour
through `~/bin/ft-sync`. Plain `ft sync` fails here: the X login is in the personal Chrome
and its cookie key is in KWallet, which `ft` cannot read. If `ft-sync` exits 2, Oystein must
log in to x.com in the personal Chrome again.

## CASS

The full setup and recovery runbook for a new machine is
[docs/cass-setup.md](docs/cass-setup.md). The standing rules are in the global file.

## Machine setup

This machine runs native CachyOS. `~/.dotfiles` is a normal repo and `install.sh` symlinks it into
`~`. The setup and restore system is `setup/bootstrap.sh`. The guide and the machine profiles are
in the private Life repo (`~/projects/life`):
`docs/computers/linux-setup.md` and
`setup/machines/<hostname>/`. This dotfiles repo is public, so never put hostnames of other
machines, IP addresses, disk UUIDs, account names or internal repo names here.

When you install a package, change a KDE setting or add a config file that both desktops should
share, record it: the package lists in `setup/packages/`, the KDE keys in `kde/` (run
`kde-config diff`, then `kde-config capture <rcfile>`; see `kde/README.md`), new links in
`install.sh`. Machine-only settings go in the Life machine profile (KDE keys in its `kde/`
folder, with `kde-config capture --host`), and new procedures in the Life docs. Never symlink a
KDE rc file: KDE replaces it on save and the link silently becomes a copy.
