---
name: gemini-decisions
description: |
  Ask Google's Gemini Decision 2 typed questions (yes/no, pick one option, or a rubric
  score) about text, images, audio, video or PDFs, and get calibrated probabilities back.
  Use for cheap bulk classification and visual checks: labelling or screening many
  images, a second blind reader, flagging defects, sorting frames into classes, or
  scoring against a rubric. Triggers: "Gemini Decision", "Decisions API",
  "gemini-decision-2", "classify these images", "ask Gemini yes or no".
allowed-tools:
  - Bash
  - Read
---

# Gemini Decision 2

Gemini Decision 2 (`gemini-decision-2`, released 2026-12-15) is a classifier, not a chat
model. You send one input and up to 1,000 typed questions about it. It returns no text,
only an answer per question with probabilities. It reads text, images, audio, video and
PDFs, up to 262,144 input tokens per request.

Price on the paid tier: $0.10 per 1M input tokens, output is free, and the shared input
is billed once however many questions you ask. So ask every question about an image in
one call.

## When to use it

- Use it for many small judgements with fixed answers: "is there an extra person",
  "which way does the chest face", "rate the blur 0 to 3". The probabilities let you
  set a threshold on dev data and measure hits and false alarms.
- Do not use it to explain, describe or reason. It cannot write. Use a chat model.
- It is a model, so treat its answers as a signal to validate, never as ground truth.
  Never let it label a test set that it is also judged on.

## Data rules

- Check the key's tier before sending anything private. On the free tier Google may use
  inputs to improve its products; on the paid tier it does not. If you do not know the
  tier, ask the user first and send only public data until they answer.
- The tier of our `GEMINI_API_KEY` is not confirmed. The `imagegen-nano-banana` skill notes it
  as free tier. So treat it as free tier: public data only, until a person has confirmed a
  paid tier.
- Follow the project's own data rules on top of this. Many projects forbid sending
  real people's video, faces or ids to any outside model.

## Key and command

The key is `GEMINI_API_KEY` in the secrets store. Never print it. Run the helper under
`with-secrets`:

```sh
D=~/.claude/skills/gemini-decisions/gemini-decide
with-secrets GEMINI_API_KEY -- $D --file frame.png \
  --q '{"facing":{"type":"choice","instructions":"Which way does the person'\''s chest face?",
        "criteria":{"toward":"toward the camera","away":"away from the camera","side":"sideways"}},
        "extra":{"type":"noul","instructions":"Is more than one person visible?"}}'
```

`--text` adds a text block, `--file` takes images and UTF-8 text files (the helper stops
with an error on a PDF, sound or video file; use the API below for those), `--res` sets image
resolution (`low`, `medium`, `high`, `ultra_high`; default `high`). Set
`GEMINI_DECIDE_LOG=path.jsonl` to log tokens per call.

## Request format (POST https://generativelanguage.googleapis.com/v1beta/decisions)

Header `x-goog-api-key`. Body:

```json
{"model": "gemini-decision-2",
 "input": [{"type": "image", "data": "<base64>", "mime_type": "image/png", "resolution": "high"},
           {"type": "text", "text": "optional context"}],
 "questions": {
   "q_yes_no":  {"type": "noul", "instructions": "Is the club visible?",
                 "criteria": {"true_description": "...", "false_description": "..."}},
   "q_choice":  {"type": "choice", "instructions": "Which swing phase?",
                 "criteria": {"address": "before the swing", "top": "top of backswing"}},
   "q_score":   {"type": "score", "instructions": "How blurred is the club?",
                 "criteria": ["sharp", "slight blur", "strong blur"]}}}
```

- `input` can also be a plain string.
- Question keys: letters, digits, `_` and `-`, up to 64 characters.
- Every question needs `type` and `instructions`. A question has no `text` field; the
  API rejects it.
- `criteria` is optional for `noul`, required for `choice` (2 to 255 options) and
  `score` (2 to 255 levels; level i scores as i).

Answers come back keyed by question id:

```json
{"noul": 0.03, "confidence": 0.97, "type": "noul"}
{"choice": "address", "probabilities": {"address": 0.99, "top": 0.003}, "confidence": 0.99}
{"score": 1, "legend": [...], "probabilities": [...], "confidence": ...}
```

For `noul`, the number is the probability of "true". A blocked input returns HTTP 400
with an `error.code` such as `safety` or `image_safety`.

## Limits

Paid tier 1: 4,500 requests per minute, 3M tokens per minute, 150,000 requests per day.
Free tier: 200 per minute, 10,000 per day. No batch API and no context caching. The
helper retries 429 and 5xx three times.

The global rules ask for a batch API above about 50 paid calls of the same kind, and this API has
none. For a larger run, ask the user first with the number of calls and the cost, or use a model
that has a batch mode.

## Good practice

- Write criteria that a person could apply without seeing your data. Vague options give
  flat probabilities.
- Validate first: run it on a labelled dev set, pick the threshold there, write the
  threshold down, then apply it to new data.
- Crop to the region the question is about (feet, hands, club) and use `high` or
  `ultra_high` resolution for small details.
- Log tokens and keep the answers file next to the images it judged.

## Docs

- API reference: https://aistudio.google.com/api-reference/decisions
- Guide: https://aistudio.google.com/docs/decisions-api
- Model page: https://aistudio.google.com/docs/models/gemini-decision-2
- On Google Cloud (Vertex): POST
  `https://aiplatform.googleapis.com/v1beta1/projects/PROJECT_ID/locations/global/decisions`
  with a gcloud bearer token.
