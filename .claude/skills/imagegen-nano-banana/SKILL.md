---
name: imagegen-nano-banana
description: |
  Generate images via Google Gemini Nano Banana Pro (gemini-3-pro-image-preview),
  the SOTA Google image model as of 2026. Use when the user wants to create,
  generate, render, or produce an image with Google / Gemini (e.g. "make me an
  image with gemini", "use nano banana", "nano banana pro", "google image gen",
  "imagen alternative"). Wraps the v1beta generateContent REST API in a small
  bash script. Supports up to 14 reference images for blending and 4K output.
  For many images (tens to thousands) use bin/nb-bulk: Vertex AI live mode with
  429 backoff, or Vertex batch prediction at half price ("bulk", "batch",
  "hundreds of images", "nano banana 3", "gemini-nano-banana-3").
allowed-tools:
  - Bash
  - Read
---

# imagegen-nano-banana — Gemini Nano Banana Pro from the CLI

Thin shell wrapper around
`POST generativelanguage.googleapis.com/v1beta/models/<model>:generateContent`.
Defaults to `gemini-3-pro-image-preview` (Nano Banana Pro). Decodes the inline
base64 image straight to a file.

## Which route to use

Start with `nb-bulk live` (Vertex AI, section "Many images"), also for one image. The single-image
script below runs on the AI Studio key `GEMINI_API_KEY`, and our notes say that key does not work
for images. What the notes say, collected on 2026-12-26 without a test call:

- **AI Studio key:** this skill says that it is free tier with a limit of 0 for image models.
  `/consult-oracles` says that the old AI Studio key has no prepaid credit and returns 402. Not
  checked: whether both mean the same key, and which one is right today.
- **Vertex AI:** the bucket in the table at the end carries the id of the Cloud project that PAL uses
  for Gemini. On 2026-12-22 billing there was off at the monthly budget cap (HTTP 403), and it is
  expected back in January 2027. Not checked: whether `nb-bulk` fails now too, and whether
  pictures count towards the same cap. If they do, a large run can also turn off the oracle calls.

If a call ends with a billing, 402 or 403 error, do not repeat it. Say so, and offer the
`imagegen-gpt-image` skill instead. When you learn which note is right, correct this section.

## Tool

```
~/.claude/skills/imagegen-nano-banana/bin/imagegen-nano-banana
```

Run with `--help` for the full flag list. Common invocations:

```bash
# Default: 1:1, 2K, gemini-3-pro-image-preview
~/.claude/skills/imagegen-nano-banana/bin/imagegen-nano-banana \
  "a cat reading a newspaper"

# Wide 4K poster
~/.claude/skills/imagegen-nano-banana/bin/imagegen-nano-banana \
  -a 16:9 -s 4K -o /tmp/sunrise.png \
  "panoramic alpine sunrise, dramatic clouds, photorealistic"

# Blend reference images
~/.claude/skills/imagegen-nano-banana/bin/imagegen-nano-banana \
  -i ref1.png -i ref2.png -i ref3.png \
  "compose these into a single cohesive product shot, studio lighting"

# Switch to faster Nano Banana 2 (Flash variant)
~/.claude/skills/imagegen-nano-banana/bin/imagegen-nano-banana \
  -m gemini-3.1-flash-image-preview \
  "a quick concept sketch of a cyberpunk corgi"

# Use Google Search grounding for up-to-date data
~/.claude/skills/imagegen-nano-banana/bin/imagegen-nano-banana --grounding \
  "infographic of today's NASDAQ close, clean editorial style"
```

## API key

Reads `GEMINI_API_KEY` in this order:

1. Environment variable.
2. `$IMAGEGEN_NANO_BANANA_KEYS_FILE` if set, else
   `~/.config/imagegen-nano-banana/keys.env` — sourced as shell `KEY=value` lines.

Here the key comes from the secret store (load `secret-lookup`), so there is no second key file:

```bash
with-secrets GEMINI_API_KEY -- ~/.claude/skills/imagegen-nano-banana/bin/imagegen-nano-banana ...
```

If the key is missing from the store, a person adds it in their own terminal with
`secret-set GEMINI_API_KEY work`. Do not make a `keys.env` file and do not type a key into a command.

Get a key from <https://aistudio.google.com/apikey>. The script exits with a
clear error if the key is missing.

## Flags

| Flag | Default | Notes |
|------|---------|-------|
| `-p, --prompt` | — | or pass as positional |
| `-o, --out` | `./imagegen-nano-banana-<ts>.<ext>` | extension follows response mime |
| `-m, --model` | `gemini-3-pro-image-preview` | see model table below |
| `-a, --aspect` | `1:1` | `16:9`, `9:16`, `4:3`, `3:4`, `21:9`, `2:3`, `3:2` |
| `-s, --size` | `2K` | `1K` / `2K` / `4K` (Pro supports all) |
| `-i, --image` | — | reference image path; repeatable |
| `--grounding` | off | enable Google Search grounding (Pro only) |
| `--thinking` | — | `low` / `medium` / `high` reasoning depth |

### Models

| Model ID | Codename | Use for |
|----------|----------|---------|
| `gemini-3-pro-image-preview` | Nano Banana Pro | Highest fidelity, 4K, complex layouts, text-in-image |
| `gemini-3.1-flash-image-preview` | Nano Banana 2 | Fast everyday generation |
| `gemini-2.5-flash-image` | Nano Banana | Original; fastest, cheapest |

## How to use this skill

1. Pick a prompt. If the user wasn't specific, ask one short clarifying question
   about subject + style + aspect ratio rather than guessing.
2. Choose the route (see "Which route to use") and run it via `Bash`. Pro at 2K typically returns in 8–12s.
3. The script prints the output path on success — show the image to the user
   (`Read` it so it renders inline, or mention the path).
4. For iteration, tweak the prompt (or add `-i previous.png` as a reference).

## Notes

- All Google-generated images carry the imperceptible **SynthID** watermark.
  Mention this if the user is producing assets where AI provenance matters.
- Multilingual text-in-image is a strength — call it out for posters/ads.
- `--grounding` adds a fixed surcharge per call but lets the model use real-time
  web context (e.g. "today's weather map", "current charts"). Pro only.
- Reference-image blend works up to ~14 inputs; the model treats them as visual
  context for the prompt, not as a starting canvas to edit.
- The default model often returns JPEG (not PNG). The script picks the file
  extension from the response mime type when no `-o` is supplied; if you do
  pass `-o foo.png`, the file will be written to that exact path even if the
  bytes are JPEG (most viewers handle the mismatch).
- If the response comes back text-only (e.g. safety filter), the script surfaces
  the model's text reply in the error message.

## Many images: `nb-bulk` (Vertex AI, live or batch)

**Rule: more than about 50 images means `nb-bulk batch`** (half price, no 429s). Write your own script only if `nb-bulk` cannot do the job, and then call Vertex batch prediction from it, not one live call per image.

`bin/nb-bulk` calls Vertex AI with Application Default Credentials, so the billing goes to a Google Cloud project, not
to an AI Studio key. For the state of both, see "Which route to use".

```bash
export NB_VERTEX_PROJECT=<project id>      # Initial Force work: see the memory note gemini-image-via-vertex
export NB_BATCH_BUCKET=gs://<bucket>       # batch only; a bucket in that project with a 30-day delete rule
B=~/.claude/skills/imagegen-nano-banana/bin/nb-bulk

# jobs.jsonl: one line per image: {"key": "a1", "prompt": "...", "images": ["in.png"], "out": "a1.png"}
$B live  jobs.jsonl out/ --cap 5                    # tens of images, now
$B batch jobs.jsonl out/ --cap 20                   # hundreds of images, half price
$B fetch jobs.jsonl out/ --job <job name printed by batch>
```

`batch` refuses while the output folder has an earlier batch that you have not fetched, so the same images are not
paid for twice. Until the fetch, that batch counts in `--cap` with its estimate.

What we learned on 2026-12-17 (synthetic-data imagegen lane, 500 golf apparel pictures):

| Fact | Detail |
|---|---|
| Vertex model ids | `gemini-nano-banana-3` (Nano Banana 3, about $0.04 an image) and `gemini-3-pro-image` (Nano Banana Pro, about $0.14). |
| Endpoint | Both exist only on the `global` location. Regional endpoints (us-central1, europe-west1, europe-west4, us-east5) return 404. |
| Live speed | One image takes 15 to 35 s. The global endpoint shares capacity with every customer and answers `429 RESOURCE_EXHAUSTED` when busy. We got about 1 image a minute; 6 parallel workers gave 3 images in 2 minutes and 62 retries. More workers do not help. |
| 429 handling | It is a busy signal, not a bill or quota problem: wait and retry the same image. `nb-bulk live` waits `--backoff` seconds, doubles up to 20 min, and stops only after 2 h without a success. Any other error stops it at once. |
| Batch | Vertex batch prediction accepts these models at half price and has no 429s. A 2-image test job was queued for 4 minutes before it ran. Google promises completion within 24 h. Always use batch for more than about 50 images (Oystein, 2026-12-21: critical); live mode only for a smoke test or fewer images. The Initial Force bucket is `gs://nb-batch-gen-lang-client-0138044607`. |
| Cost | Every image gets a ledger row (`OUTDIR/ledger.jsonl`) with the real token counts. `--cap` is per output folder. The Nano Banana 3 rate is from third-party pages; check the Cloud bill. |
| Terms | Google's terms forbid using the outputs to build competing models. Show and score Gemini pictures freely, but ask before using them as training targets. |
