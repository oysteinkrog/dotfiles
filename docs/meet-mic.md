# Mic + System Audio for Calls

A virtual mic, "Mic + system audio", for Google Meet, Slack huddles and other calls. It
mixes the default mic with every computer sound except Chrome and Slack. People in the call hear
you, the voice assistant, Swing Catalyst and any video you play, but not their own voices
played back. Oystein asked for it on 2026-12-08, during a Meet call with a voice
assistant demo. It is set up on both desktops.

## How to use it

In Meet: Settings, Audio, Microphone: **Mic + system audio**. In Slack: Preferences,
Audio and video, Microphone: the same. Leave the system's default mic on the real mic.

## How it works

Three devices, made by `meet-mix.conf` in each machine's profile (Life repo,
`setup/machines/<host>/pipewire/meet-mix.conf`):

| Device | Kind | What it does |
|---|---|---|
| Share to meeting | output, the default | Everything that plays here goes to the speakers and into the mix |
| Speakers (not shared) | output | Plays on the speakers only |
| Mic + system audio | mic | The default mic plus "Share to meeting" |

The WirePlumber rule `.config/wireplumber/wireplumber.conf.d/52-chrome-not-shared.conf`
sends Chrome's and Slack's sound to "Speakers (not shared)". That keeps the call's own audio out of
the mix, for Meet and for Slack huddles. All other Chrome and Slack sound stays out too, for example a YouTube tab or a Slack notification.

The real output is per machine, so the conf file is per machine: each profile's
`meet-mix.conf` names its own output in its two `target.object` lines. The mic needs
no name: the mix takes the default mic.

## Setup on a machine

1. Copy `meet-mix.conf` from another machine profile into this machine's
   `pipewire/` folder, and set the two `target.object` lines to this machine's real
   output (`pactl list short sinks`).
2. Add `meet-mix.conf` to `HOST_PIPEWIRE_CONFS` in the profile's `host.sh`.
   `setup/bootstrap.sh` links it into `~/.config/pipewire/filter-chain.conf.d/`.
3. `systemctl --user restart filter-chain wireplumber`. This drops sound for about a
   second, so do not do it during a call.
4. Make "Share to meeting" the default output once. WirePlumber remembers it:
   `wpctl set-default "$(pw-cli info share_to_meet | awk '/^\s*id:/{print $2; exit}')"`.

## Checks and problems

- `pactl list short sinks` shows `share_to_meet` and `speakers_private`, and
  `pactl list short sources` shows `meet_mic`.
- People hear an echo of themselves: Chrome's sound is in the mix. Check with
  `pactl list sink-inputs` that Chrome and Slack play on `speakers_private`. The rule matches the
  process names `chrome` and `slack`; another browser or call app needs its own match.
- Never make "Mic + system audio" the default mic. The mix takes the default mic, so it
  would then feed into itself.
- No sound at all after a change: the `target.object` output name is wrong for this
  machine, or filter-chain did not restart.
