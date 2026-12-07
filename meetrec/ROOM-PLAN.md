# meetrec Room Recorder Plan

An Android app records an in-person meeting on one phone on the table. It sends the
audio to the desktop over the tailnet, and meetrec transcribes it there with names.
Started 2026-12-07.

## Decisions

Astra and Neon were asked the five design questions on 2026-12-07. They agreed on
all five.

| Question | Choice | Why |
|---|---|---|
| Stack | Native Kotlin, Jetpack Compose with Material 3 | A microphone foreground service needs native code in any stack. Compose instead of XML (Neon's pick) because the UI should look good. |
| Audio | 16 kHz mono 16-bit PCM, 30 s WAV chunks, `VOICE_RECOGNITION` source with AGC, noise suppression and echo cancellation off. `UNPROCESSED` as a setting to A/B test | 16 kHz is what whisper and the diarizer use, so nothing is lost. No codec to go wrong. About 230 MB for 2 hours. |
| Upload | Push from the phone to a desktop HTTP endpoint on the tailnet IP, with a per-phone bearer token | The phone retries whenever the desktop is back. A pull would need a server on the phone, which One UI kills. |
| Diarizer | senko (already in meetrec), CAM++ voiceprints | The voiceprint library is already CAM++. Try pyannote community-1 only if room results are poor. Sortformer is out (4 speakers at most). |
| Desktop side | A separate `meetrec-inbox` service writing to `~/meetings/.inbox` | The tray and Chrome extension API stay on loopback. A restart of one never drops the other. |

## Phone app (`android/`)

- `RecorderService`: foreground service of type `microphone`, partial wake lock while
  recording. `AudioRecord` at 16 kHz into a `.part` file. Every 30 s the chunk gets
  its WAV header, an fsync and a rename to `chunk-00012.wav`. Each chunk records its
  wall-clock start, so a gap (mic taken by a phone call, app killed) stays a gap on
  the desktop timeline.
- After a kill, the next start turns any `.part` file into a normal chunk from its
  byte length. Audio spoken while the app was dead is lost; the app says so.
- Free space is checked before and during recording. Below 300 MB the app stops,
  saves what it has, and says why.
- `Uploader` (WorkManager): one unique job per recording, needs a network, retries
  with backoff, survives reboot. It runs after each chunk, at stop, every 15 minutes,
  and from a "Sync now" button.
- The phone deletes a chunk only after the desktop returns its sha256 receipt. It
  deletes the recording only after the desktop confirms the whole manifest. A
  setting keeps confirmed audio for some days (default 3).
- Screen: one big record button, elapsed time, a live level meter, a red recording
  state, and a list of recordings with their upload state ("On phone", "Uploading
  12 of 40", "Safe on desktop"). A short reminder at each start: "Tell the room you
  are recording." It does not block.
- Pairing: `meetrec phone pair` on the desktop shows a QR code with the URL and the
  token. The app scans it. Cleartext HTTP is allowed only to the hosts listed at build
  time in `local.properties` (not committed).

## Desktop (`meetrec/inbox.py`)

- `PUT /v1/recordings/<id>/chunks/<n>` with `X-Sha256`. The service writes to a temp
  file, checks the hash, fsyncs the file and the folder, renames it, and answers
  with the receipt. The same hash again gets the same receipt. A different hash at
  the same index gets 409.
- `POST /v1/recordings/<id>/complete` with the manifest (chunk list, hashes, start
  times, title). When every chunk is there, the service builds a normal recording
  folder in `.queue/` (app `room`, one `room` track per chunk with its `offset_s`),
  marks the inbox entry done, and starts `meetrec-process.service`. Repeating the
  call is safe.
- `GET /v1/recordings/<id>` returns what the desktop has.
- Bearer token in `~/meetings/phone-tokens.json`. Body size capped. Binds the tailnet
  IP only, retries the bind until the tailnet is up.
- `meetrec status` and the tray show uploads in progress.

## Processing a room recording

- `process()` sees a `room` track and takes the room path: one track, senko on all of
  it, no "me versus others" split.
- Every cluster is matched against the voiceprints, including the recorder's own. The rest
  are labelled Speaker 1, Speaker 2, and so on. `meetrec label` works as today.
- Voiceprints get a domain tag (`call` or `room`). Room clusters match room prints
  first, then call prints. Names confirmed with `meetrec label` enroll as room prints.
- `meetrec voices --enroll-me` builds the recorder's print from the mic tracks of past
  calls, since call recordings never enrolled him.
- Keep the 0.6 threshold and 0.08 margin until 2 or 3 real room meetings give data.

## Order of work

1. Desktop inbox service, tests, systemd unit.
2. Room path in `process.py`, voiceprint domains, `--enroll-me`.
3. Android app: recorder, chunk files, uploader, UI, pairing.
4. Build the APK. Ask the phone's owner before the first sideload.
5. Test: a 2-hour screen-off recording, a kill during recording, the desktop off for
   part of it, airplane mode during upload.

## Rules kept

- No recordings, transcripts, names, hostnames or IPs in this public repo. Machine
  facts go in the Life repo.
- Transcription stays local on the GPU.
