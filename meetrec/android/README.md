# meetrec Recorder for Android

Records an in-person meeting on a phone on the table and sends the audio to the
desktop, where meetrec transcribes it with speaker names. The design is in
`../ROOM-PLAN.md`.

## Build

Needs the Android SDK (platform 37.2, build tools 37) and JDK 21. Create
`local.properties` next to this file. It is not committed:

```properties
sdk.dir=/opt/android-sdk
# Hosts the app may reach over plain HTTP: the desktop's tailnet name and IP.
meetrec.cleartextHosts=my-desktop,100.64.0.1
```

```sh
JAVA_HOME=/usr/lib/jvm/java-21-openjdk heavy-build ./gradlew --no-daemon assembleRelease
adb install -r app/build/outputs/apk/release/app-release.apk
```

The release build is signed with the build machine's debug key, so later builds
install over it. A build on another machine needs that same key.

## Pair

1. On the desktop: `meetrec phone pair --name phone`. It shows a QR code.
2. Scan it with the phone's camera app, or in the app under Settings, Scan code.
3. The desktop's firewall must let the phone's tailnet IP reach port 47834.

## How it behaves

- Records 16 kHz mono 16-bit PCM in 30 s WAV chunks, in a foreground service that
  keeps going with the screen off.
- Each chunk goes to the desktop as soon as it is closed. The phone keeps it until
  the desktop returns its sha256, and keeps the recording until the desktop confirms
  the whole manifest. Settings decide how many days confirmed audio stays.
- With the desktop asleep or off the tailnet, uploads retry with backoff and a sweep
  every 15 minutes. "Sync now" retries at once.
- If Android kills the app mid-recording, the next start saves the unfinished chunk
  and marks the recording as cut short. Audio spoken while the app was dead is lost.
- If a phone call takes the microphone, the app records silence until it is free, so
  the timeline stays right.
- Recording stops by itself below 300 MB free space and keeps what it has.

## On the phone

- Settings, Battery: allow meetrec to run without limits. In One UI, also set the
  app's Battery to Unrestricted.
- The microphone source is a setting. "Voice recognition" (default) has no level
  or noise processing. "Unprocessed" is worth an A/B test in a real room.
