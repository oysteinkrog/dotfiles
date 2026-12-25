---
name: codex-look
description: |
  Get a second opinion on an image by asking the OpenAI Codex CLI to look at it.
  Use when the user wants Codex (GPT) to analyze an image they (or you) just looked at,
  asks for "a second opinion on this image", says "have codex look at it", or wants
  cross-model verification of a screenshot, photo, diagram, or any image file.
allowed-tools:
  - Bash
  - Read
---

# codex-look — Image Second Opinion via Codex CLI

Use `astra-ask` (it calls OpenAI Codex) to analyze an image for a second opinion.
Useful when you (Claude / Opus) have already looked at an image and the user wants
verification from a different model, or when the user explicitly asks Codex.

## When to trigger

- User says "second opinion on this image", "ask codex", "have codex look", "codex-look"
- User pastes/attaches an image and asks for cross-model verification
- You just analyzed an image and the user wants a different model's take

## The exact command

One Bash call per step, with full literal paths. The folder holds only the image and the prompt:

```bash
mkdir /var/tmp/claude/astra/<session>-look-<n>   # without -p: it must fail when the name is in use
cp /full/path/screenshot.png /var/tmp/claude/astra/<session>-look-<n>/picture.png
```

Write the question to `prompt.md` in that folder with the Write tool. Then:

```bash
astra-ask /var/tmp/claude/astra/<session>-look-<n> --image picture.png
```

Read `out.md` in the folder for the answer.

- `astra-ask` turns off the shell tools, the apps, the plugins and every MCP server, and checks that
  before the call. It also picks the model.
- **Give Codex only the attached image and `prompt.md`.** Do not count on it to open another file, crop
  or zoom. Make a crop yourself and attach it as a second image. Paste any text it needs into `prompt.md`.
- More images: copy each one into the folder and repeat `--image`. A file without `--image` is refused.
- Each look needs a new folder. `astra-ask` never writes over an answer.

## Workflow

1. Confirm the image path exists (`ls -la <path>`). Resolve `~` to absolute first.
2. If the user has not already given a prompt, frame one that mirrors what *you* were
   asked about the image — Codex needs to know what to look for.
3. Run the commands above. A look typically takes 10-60s.
4. Read `out.md` in the folder and present Codex's answer to the user, clearly
   labelled as "Codex says:" so they can compare against your own analysis.
5. If your reading and Codex's disagree, note the disagreement explicitly — that's
   the whole value of a second opinion.

## Notes

- Supported formats: anything Codex / the upstream model accepts (PNG, JPG, WEBP, etc.).
- If `astra-ask` does not end with 0, there is no answer. Its last line says why, and `run.log` in the
  folder has the text from Codex. Exit code 3 means that a tool or server was still on: no call was made.
- Codex login state is per-user; if you get an auth error, ask the user to run
  `! codex login` themselves.
