<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Solo icon">
</p>

<h1 align="center">Solo - Voice Isolation Utility</h1>

<p align="center">
  <a href="https://github.com/ilirhushi/mac-voice-isolator/actions/workflows/build.yml"><img src="https://github.com/ilirhushi/mac-voice-isolator/actions/workflows/build.yml/badge.svg" alt="Build"></a>
  <a href="https://github.com/ilirhushi/mac-voice-isolator/releases/latest"><img src="https://img.shields.io/github/v/release/ilirhushi/mac-voice-isolator?label=download" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Apple%20Silicon-black?logo=apple" alt="macOS 13+, Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <a href="https://www.buymeacoffee.com/ilirhushi"><img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-support-FFDD00?logo=buymeacoffee&logoColor=black" alt="Buy me a coffee"></a>
</p>

<!-- Screenshot: save a capture of the menu bar panel as docs/screenshot.png, then uncomment:
<p align="center"><img src="docs/screenshot.png" width="360" alt="Solo menu bar panel"></p>
-->

**Solo** is Promostrat's fork of [Mac Voice Isolator](https://github.com/ilirhushi/mac-voice-isolator)
by ilirhushi (MIT), renamed in this fork; the upstream project's credit and licence are kept below.

A local, offline Krisp-style voice filter for macOS (Apple Silicon). It adds a
virtual microphone called **Solo Microphone (Isolated)**. Pick it in Zoom, Google
Meet, Teams, Discord, OBS or any other app, and they hear only your voice:

- **Remove background noise**: keyboard, fans, traffic, dogs, music (DPDFNet, full 48 kHz band).
- **Only my voice**: mutes other people talking near you (VoxLock target-speaker isolation,
  trained on a 12 second sample of your voice).

Everything runs on your Mac. No account, no subscription, no network access at runtime.

## How it works

```
 your real mic ──► Solo.app ──► Solo Microphone (Isolated) ──► Zoom / Meet / ...
                   (menu bar)               (virtual audio driver)
                   1. DPDFNet: noise out
                   2. VoxLock: other voices out
```

| Part | What it is |
|---|---|
| `Driver/` | CoreAudio Audio Server Plug-In (C++, [libASPL](https://github.com/gavv/libASPL)). A loopback device: the app plays into its output side, call apps record from its input side. |
| `App/` | SwiftUI menu bar app. Two AUHAL units move audio through lock-free rings (`CAudioIO`, plain C so the realtime threads never touch Swift's allocator); a processing thread runs the models through the [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) C API with a statically linked ONNX Runtime. |
| Models | `dpdfnet2_48khz_hr.onnx` (10 MB) for noise, VoxLock int8 (`enroll.onnx` + `chunk_int8.onnx`, 79 MB) for voice isolation. Bundled inside the app. |

The real mic is only open while an app reads Solo Microphone (or the panel or Settings is open).
The panel's status says **Ready · <mic>** (grey) when no app is using Solo, and names who is
listening when one is: **Raycast listening**, **Zoom listening**, **Google Chrome listening**
(Google Meet), **Raycast and Zoom listening**, or **3 apps listening**. Solo asks macOS which apps
read its mic; a call in Safari may show plain **Listening**, because Safari's audio runs in a macOS
system process.

Added latency is about the processing chunk (40 ms by default) plus about 25 ms of model
look-ahead and a small safety buffer, so around 80 to 100 ms in total.

## Install

**Download:** grab the latest zip from [Releases](https://github.com/ilirhushi/mac-voice-isolator/releases/latest),
unzip it, and run `./install.sh` in Terminal from that folder. It asks for your password once
to install the virtual microphone driver.

The app is free and open source but not notarized by Apple, so the script clears macOS's
download quarantine flag for it. If you prefer, build it yourself instead:

## Build from source

Requirements: macOS 13+, Apple Silicon, Xcode 15+ (or its Command Line Tools with Swift 5.9+). Nothing else to install.

```bash
scripts/build.sh     # downloads dependencies once, builds driver + app into ./build
scripts/install.sh   # installs the driver (asks for your password) and the app
scripts/install.sh --app-only   # app updates: replaces only the app, no password (driver must be installed)
```

Then:

1. Click the menu bar icon. Allow microphone access when macOS asks.
2. Click **Train my voice...** and read the text for 12 seconds in a quiet room.
3. In your call app (or Raycast), choose **Solo Microphone (Isolated)** as the microphone.

To remove everything: `scripts/uninstall.sh`.

The install and uninstall scripts refuse to run while Raycast is dictating (they would restart
the audio system and quit the app mid-dictation): "Raycast is dictating. Nothing was changed.
Run this again when Raycast finishes." They ask the app binary (`VoiceIsolator
--raycast-dictating`: exit 0 not dictating, 3 dictating, anything else couldn't tell) and also
refuse when it can't tell, when it hangs for 10 s, or when the app has no such check. The
installers ask again right before restarting the audio system and right before quitting the
app; if Raycast started dictating in between, they stop there and say what's already done
(for example "Driver updated, app not replaced."). The shared check is
`scripts/raycast-guard.sh` (the release zip carries it beside the scripts).

They also refuse when `/Applications/Solo.app` is a different app (another vendor's Solo):
"/Applications/Solo.app is another app; nothing was changed."

Renamed from Mac Voice Isolator: the installers remove `Mac Voice Isolator.app` and install
`Solo.app`. Bundle id, settings and voice training carry over (only the visible names
changed). Microphone and Accessibility permissions carry over when the new app is signed with
the same certificate as the old one (builds signed with the certificate named in
`.signing-identity` are); ad-hoc signed builds, including the downloaded releases, may ask for
them again. Launch at login
follows the app to `/Applications/Solo.app` once the old copy is gone. The virtual mic's name
changes, so pick **Solo Microphone (Isolated)** again in Raycast and your call apps.

## Settings

- **Microphone**: which real mic to clean up (default follows the system input, and never the virtual mic itself).
- **Latency**: 20 ms (snappiest, more CPU), 40 ms (default), 80 ms (lightest).
- **Output gain**: boost or cut the cleaned signal.
- **Launch at login**.
- **Voice training** (this fork 1.7.1+): under each mic, **My voice (main training)** first, with
  how well it recognises you ("Recognises you: fair (0.61 typical, 0.47 low)", "Counts as you
  from a voice match of 0.37"), **Retrain…** (on the mic in use) and **Delete**. Delete asks in
  the window first (so does the training window's delete): Only my voice stops removing other
  voices on that mic until you train it again, and your speaking styles there are kept but not
  used until then; deleting the last trained mic turns Only my voice off. It removes that mic's
  recording and its voice profiles only. A mic in use without training shows **My voice: not
  trained** with **Train…**. The panel's Only my voice menu holds only the ways it works and Off;
  on a mic not trained yet the row shows **Train my voice…** instead.

The power switch at the top turns processing off; the virtual mic then passes your real mic through unchanged, so call apps keep working.

### Dictation key (F18, this fork 1.4.0+)

For **Raycast** dictation started and stopped with plain **F18**. The audio reaches the
dictating app about half a second behind your voice, so stopping right after your last word used
to cut it off. With **Hold F18 until dictation audio is delivered** on (Settings, default on):

- The app tells starting from stopping by Raycast's small dictation indicator: while Raycast
  dictates it shows a little on-screen window, and the app checks for it (only which app owns a
  window, its layer and its size; never titles or content) ten times a second, only while an app
  is reading Solo Microphone (Isolated). If it can't be sure, it treats the press as a start and
  lets it straight through.
- **Starting** (no indicator): F18 goes straight through, and the real mic opens at once so your
  first words aren't clipped.
- **Stopping** (the indicator is up): the app keeps the key back until everything you said
  before pressing it has reached the dictating app, then sends F18 itself. Usually about half a
  second; never more than 2 s. Pressing F18 again during that wait is ignored (the stop is
  already on its way).
- Cmd, Option, Control or Shift with F18, and every other key, pass through untouched. Keys you
  type during that short wait reach apps before the delayed F18, except **Escape**: it sends the
  held F18 at once and then the Escape, so the dictation stops (keeping its text) first.
- The menu bar panel shows one small line under the status: what F18 does now, and after each
  stop how long it was held ("F18: last stop held 0.62 s for your last words").
- After it sends F18, the app checks that Raycast's indicator goes away. Raycast can take many
  seconds to finish a transcription, so an indicator still up 1.5 s later is only watched (once a
  second). If it is still up 60 s after the app sent F18, the app concludes Raycast ignored it,
  and F18 goes straight through (Settings shows "Raycast didn't respond to the held F18; passing
  F18 straight through") until you turn the setting off and on, or quit and reopen Solo. F18
  pressed while Raycast's indicator is still up after a held stop goes straight through (it
  can't tell a stop from a new start then), and that check then no longer switches anything off.
- If the indicator has never been seen after three starts (say Raycast redesigns it), F18 isn't
  held and the panel says "F18: goes straight to Raycast (can't see Raycast's dictation
  indicator)"; holding resumes by itself once the indicator is seen.
- Starting also opens the real mic for 4 s even if the dictating app uses another mic, so the
  orange mic dot can show briefly then.

This needs **Accessibility** permission (System Settings > Privacy & Security > Accessibility),
because the app has to see and hold back a key. macOS asks once; Settings shows whether it's
allowed, with a button to that pane. Watching the indicator needs no extra permission (no
Screen Recording: window titles and content are never read). The app looks only at F18 (and at Escape while it holds
F18) and returns every other key unchanged without reading it. Without the permission, with the setting off, or whenever the app
isn't running (quit or crashed), F18 goes straight to the dictating app as before. The
permission belongs to the app's signature: a build signed with a different identity has to be
allowed again.

### Other voices to reject (this fork 1.5.0+)

With the **Speaker gate** (or Speaker gate + voice filter), a colleague whose voice is a bit like
yours can sometimes count as you. Train the colleagues who talk near you, and a voice that sounds
closer to one of them than to you is kept out:

- **Settings > Voice training > Other voices to reject on <mic>**, then **Train another voice...**.
  The window records 30 seconds through your mic: your colleague talks normally from where they
  usually sit or stand (not into your mic), and you stay silent. Give them a name if you like
  (it stays on this Mac and is never written to the log). Up to 6 per mic, counting ones not in
  use; each mic has its own. A recording with too little speech isn't kept.
- Each one shows how well the recording recognises them and whether it's in use. A recording
  that is mostly you, or too weak, is never used, and says why.
- Once you're talking, your own words come first: one mixed moment while you both talk can't cut
  you. A colleague who keeps talking after you is kept out again after about half a second, but
  roughly the first second of a reply that follows you with no pause still gets through (as it
  did before this feature).
- With nobody trained, other voices change nothing. The stricter first half-second (passed on
  level only within 9 dB of your trained level, was 12) applies to everyone.
- The panel's voice match line says "closer to Colleague 1" when a colleague's voice won.
- **Delete** removes the recording and everything derived from it. The files live next to your
  own training in `~/Library/Application Support/VoiceIsolator/` (`other-voices.json`,
  `other-voice-48k-*.f32`, and the voice profiles in `profiles-titanet-small/`), readable only
  by you, and never leave the Mac.
- Recordings already made (48 kHz mono WAV, on the same mic) can be imported **with the app
  quit** (it refuses while the app runs):
  `"Solo.app/Contents/MacOS/VoiceIsolator" --import-other-voice file.wav --mic-name "<mic>" --label "<name>"`
  (`--list-mics` lists the names).

### Speaking styles (this fork 1.7.0+)

The speaker gate recognises you by your voice training. When you mumble, chew, sound tired,
drink or dictate in short bursts you sound different, and it used to cut some of those words.
Record how you sound then, and it also recognises you that way:

- **Settings > Voice training** (Retrain… beside My voice, or Record… beside a style) opens the training window. Its
  **What to record** menu starts on **My voice** (your training, as before), then **Dictating,
  Mumbling, Chewing, Tired, Drinking, Dictation bursts**, each with a tick once recorded on this
  mic. Each records 30 seconds with the same level meter and a one-line instruction. Recording a
  style again replaces it. Styles need **My voice** on that mic first.
- **Settings > Voice training** shows under each mic **Speaking styles · 4 of 6 recorded**, and
  each style as **In use**, **Checking…**, or **Not used** with the reason ("doesn't sound like
  your training", "too close to Colleague 2"), with **Delete** (and **Record…** on the mic in
  use). Colleague names appear only there, never in the log.
- A style is used only if it sounds like your training and doesn't let a trained colleague
  through; on a clash the colleague is kept and the style left out. All six are on by default,
  each subject to those checks. Your score is the best of your training and your styles; a style
  counts only from a voice match of 0.42, and your training's own threshold still decides.
- Each dictation's log line ends with how you were matched, for example "voice match median
  0.48 over 212 windows (186 as you), matched as: training 64%, mumbling 21%, tired 15%".
- Clips already recorded (48 kHz mono WAV, on the same mic) are imported **with Solo quit**
  (it refuses while Solo runs or Raycast dictates), then Solo opens again:
  `scripts/import-voice-styles.sh "<folder>" --mic-name "<mic>"` maps "1 normal.wav" to
  Dictating, "2 mumble.wav" to Mumbling, … "6 dictation bursts.wav" to Dictation bursts. One clip:
  `"Solo.app/Contents/MacOS/VoiceIsolator" --import-voice-style file.wav --style mumbling --mic-name "<mic>"`.
- Files: `voice-styles.json` and `voice-style-48k-*.f32` beside your training, profiles in
  `profiles-titanet-small/`, owner-only.

**Voice matcher (1.7.0):** voices are matched with NVIDIA NeMo TitaNet-small (WeSpeaker ResNet34
until 1.6.3), about a quarter of the CPU per match. On first launch Solo re-checks your training,
then your colleagues, then your styles in the background (a few seconds each); meanwhile the
panel says "Checking your voice training on this mic" and other voices aren't removed. The 1.6.x
profiles are kept untouched, so installing 1.6.3 again still works.

In this fork (1.3.0+) the virtual mic (Solo Microphone (Isolated)) only exists while the app is running: quit it (or if it crashes) and the mic disappears within a few seconds, so apps fall back to their next microphone instead of recording silence.

## Limits

- "Only my voice" works at 16 kHz (the VoxLock model's rate), which is the same as most call apps send. Noise removal alone keeps the full 48 kHz band.
- If you and someone else talk at exactly the same time, some of their voice can leak through.
- After an app-only install the driver's own listener count can stop answering until the next full
  install or restart; Solo then relies on macOS's list of apps reading its mic (1.6.2), which is
  logged once in the diagnostics.
- The driver and app are ad-hoc signed for your own Mac. To share the app with others you would need an Apple Developer ID and notarization.

## Releasing (maintainers)

Push a version tag and GitHub Actions builds and publishes the release zip:

```bash
git tag v1.0.0 && git push origin v1.0.0
```

## Contributing

Bug reports and pull requests are welcome. Please use the issue templates, and include
your macOS version, Mac model and microphone for audio problems.

## Support

Solo is built on [Mac Voice Isolator](https://github.com/ilirhushi/mac-voice-isolator) by ilirhushi,
which is free and open source. If it saves you a Krisp subscription and you'd like
to say thanks, you can [buy me a coffee](https://www.buymeacoffee.com/ilirhushi).

## License

MIT, see [LICENSE](LICENSE). Third-party libraries and models (libASPL, sherpa-onnx,
ONNX Runtime, DPDFNet, VoxLock) are MIT or Apache-2.0; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
