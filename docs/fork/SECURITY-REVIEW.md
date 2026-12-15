# Security and technical review (Promostrat fork)

Reviewed 10 Dec 2026 against upstream `ilirhushi/mac-voice-isolator` at `18fa327` (v1.1.0, tagged
`baseline-upstream-v1.1.0` in this fork). Machine: MacBook Pro (M1 Pro), macOS 27.2.1, Xcode 27.2.

Scope: every line of the project's own code (app, driver, scripts, CI), the build outputs, and the
provenance of every downloaded dependency. Not in scope: auditing the third-party libraries' own
source (libASPL, sherpa-onnx, ONNX Runtime) or the model weights beyond provenance.

**Verdict: safe to install.** No network code, no hidden persistence, no privilege beyond the one
`sudo` step that copies the driver. Findings below are hardening and reliability items, none
blocking.

## What was checked and what was found

| Area | Finding | Risk |
|---|---|---|
| Build and fetch scripts | `fetch-deps.sh` downloads 3 archives over HTTPS and checks a pinned SHA-256 for each; aborts on mismatch. libASPL is `git clone --branch v3.1.2` (a tag, not a commit). | Low. Tags can be moved; fork pins the commit (`47f688ed`). |
| Dependency provenance | All three downloads match the SHA-256 digests GitHub itself computed for the official `k2-fsa/sherpa-onnx` release assets (models uploaded by its maintainer, runtime built by its CI). sherpa-onnx: ~16.5k stars. VoxLock: Apache-2.0, 144 stars, created Oct 2026. | Low. Trust root is the sherpa-onnx project, not the upstream author's hashes. |
| Install scripts | `install.sh`: `sudo` copies the driver to `/Library/Audio/Plug-Ins/HAL`, sets root ownership, restarts `coreaudiod` (sound drops for ~1 s). App copied to `/Applications` without sudo. Nothing else. | Low. |
| HAL driver | 246 lines of C++ on libASPL. Links only CoreFoundation, libc++, libSystem. No file, network or process calls. Loopback ring plus a custom property counting which apps listen. Runs inside macOS's sandboxed audio-driver host, not as a kernel extension. | Low. Unsynchronised ring read/write can at worst glitch a sample, not crash. |
| Entitlements and signing | Ad-hoc signed, no entitlements, no hardened runtime, not sandboxed, not notarised. Built locally so no quarantine flag is involved; only the release-zip installer strips quarantine. | Low for a locally built app. Side effect: macOS may re-ask for microphone access after each rebuild (ad-hoc signatures change). |
| Permissions | Microphone only (standard macOS prompt). No accessibility, screen recording, input monitoring, files or contacts. | Low. |
| Network | No socket, DNS, URL-session or CFNetwork imports in either binary. `dlopen` is present only through ONNX Runtime's plug-in loader; the app requests the plain CPU provider. Runtime check with `lsof -i` after install (see below). | None found. |
| Voice enrolment | 12 s of your voice stored as raw 48 kHz floats at `~/Library/Application Support/VoiceIsolator/voice-sample-48k.f32` (2.3 MB). Not encrypted; protected by `~/Library` being owner-only (`drwx------`). Never transmitted. Deleted by the in-app button and by `uninstall.sh`. | Low. It is a biometric-like sample, so it stays out of any sync or backup you don't control. |
| Persistence | Launch at login only if you tick it (`SMAppService`, visible in System Settings → Login Items). No launch agents, daemons or helpers. | None. |
| Uninstall | `uninstall.sh` removes app, driver, voice sample and settings. Misses the login-item registration and the microphone permission record. | Low. Fork adds both. |
| CI (GitHub Actions) | Builds on push; `release.yml` publishes a zip on a `v*` tag. Actions are off by default on forks. | None for local use. |

Runtime network check (after install): `lsof -i -a -p $(pgrep VoiceIsolator)` must print nothing
while audio is running.

## Reliability findings that affect your use case

Measured offline with a small bench harness (the app's own model wrapper, 40 ms chunks, synthetic voices
from macOS `say`), M1 Pro under normal working load.

1. **The default setting can't keep up on this Mac.** VoxLock at 40 ms with 1 thread (the app's
   default) needs 56 ms per 40 ms chunk: 140% of real time. Audio would back up, then be dropped.
   2 threads: 86%. 4 threads: 61%. 80 ms with 1 thread: 103%. Upstream only uses 2 threads at 20 ms.
2. **Start of dictation will be clipped.** Since v1.1.0 the app closes the real mic until an app
   listens to the virtual mic, and reloads the models every time it reopens. VoxLock takes about
   0.9 s to load, so the first second or so of each Raycast dictation is lost or delayed.
3. **Silent pass-through.** If your voice sample fails to load into the model, the app passes
   unfiltered audio with no warning. If the selected mic disconnects, it silently switches to
   another mic (usually the built-in one).
4. **Suppression quality depends on how different the voices are.** A female colleague voice was
   cut by 44 to 52 dB in pauses and while overlapping. A male voice of the same accent as "me" got
   through almost untouched, even alone. Synthetic voices exaggerate this; the real test is your
   voice against your colleagues'.
5. **Configuration trap:** Raycast is set to use the system default input. If you make Voice
   Isolator Microphone the system default, the app's "System default" source would fall back to the
   built-in mic, so the Hollyland must be picked explicitly in the app.

## Addendum: 1.3.0 driver change (10 Dec 2026)

The driver gained two settable custom properties on its plugin object (`'viHb'` ping, `'viBy'`
goodbye) and one ordinary worker thread that adds or removes the device. Any local process can set
them; the worst it can do is keep the virtual mic visible or hide it for a few seconds (no data,
no code path, values ignored). Nothing was added to the realtime audio path. An adversarial review
(ThreadSanitizer and a concurrent stress run against the built driver, lock order checked in libASPL
v3.1.2) found no Critical issues; its fixes are in. Still no file, network or process calls.

## Addendum: 1.4.0 F18 key tap (15 Dec 2026)

The app can now hold the Accessibility permission and installs a keyboard event tap (HID level,
keyDown/keyUp only) while the "Hold F18" setting is on.
- **What the permission allows is broader than the tap.** Accessibility lets any code in the app
  watch and control other apps' interfaces and post input, not just see F18. The app uses it only
  for this tap and for posting F18 (and re-posting an Escape pressed during a hold); granting it
  is Caleb's call.
- A keyboard tap can see every keystroke, so the code is kept narrow: the callback reads the
  keycode first and returns any key other than F18 (79), or Escape (53) during a hold, unchanged
  without reading anything else. Nothing about keys is stored or logged beyond "F18" and
  "Escape" lines. The only events it creates are F18 down/up and a copy of the held-up Escape,
  tagged with a fixed `eventSourceUserData` value. No new file, network or process calls.
- Without the permission no tap is installed. The tap lives on its own thread and ends with the
  app, so a crash can't leave F18 held back for good; but a stop swallowed at the moment of a
  crash is lost, and the dictating app keeps listening until the virtual mic disappears (about
  5 s later, the driver heartbeat).
- Removing the permission (or turning the setting off) removes the tap. Noticing a removed
  permission is best effort: the app re-checks when macOS announces an Accessibility change and
  whenever Settings opens; until then macOS simply stops delivering keys to the tap.

## Addendum: 1.4.2 reading Raycast's window list (15 Dec 2026)

To tell a stop from a start, the app asks macOS for the list of on-screen windows
(`CGWindowListCopyWindowInfo`, on-screen only) ten times a second, only while an app reads the
virtual mic and the F18 setting is on (otherwise not at all). From each entry it reads the owner's
process id and name, the window layer and the window's size, and only to answer "does Raycast
(bundle `com.raycast.macos`) show a window at layer 101 under 80 pt tall?". It never reads window
titles or content, never takes screenshots, and stores and logs nothing about other apps'
windows. That needs no Screen Recording permission (macOS leaves window titles out of the list
for apps without it; owner, layer and bounds are always present). Raycast's process ids come from
`NSRunningApplication`. Measured cost: about 0.25 ms per look, 0.3% of one core at 10 Hz.

## Addendum: 1.5.0 other voices to reject (15 Dec 2026)

The app now stores **other people's voice recordings and voice prints** on this Mac: a recording
of each colleague he trains (or imports), its voice profile (an averaged speaker embedding, from
which the voice can be recognised but not recreated) and the name he types.
- Where: `~/Library/Application Support/VoiceIsolator/`: `other-voices.json` (id, a hash of the
  mic's UID, name, date, recording fingerprint), `other-voice-48k-<id>.f32` (raw audio),
  `other-voice-profile-<fingerprint>.json` (profile), plus two empty lock files. Each file is
  created owner-only (0600) from its first byte. Nothing is uploaded, synced by the app or sent
  anywhere; the models run locally. His own profile now also keeps his 1 s training windows'
  embeddings (same file, same permissions) for the check that a colleague can't mute him.
- A recording with too little speech is checked before it is stored and isn't kept. Files the
  list doesn't name (after a crash) are removed at launch. A list that can't be read is never
  overwritten, so no recording is orphaned out of Settings' reach.
- The names never go in the diagnostics log or the replay report (voices are numbered there);
  the diagnostics report gives counts per mic only. Names are kept to one line without control
  characters. The replay report's raw audio already held colleagues' voices before this change.
- **How to delete:** Settings > Voice training > Delete next to each voice removes its recording,
  its list entry and its profile. Or quit the app and delete `other-voices.json`,
  `other-voice-48k-*.f32` and `other-voice-profile-*.json` from the folder above;
  `scripts/uninstall.sh` removes the app's folder as for his own training.
- Ask colleagues before recording them: the window tells him to have them talk, and the recording
  is theirs to have deleted.
- The command-line import (`--import-other-voice`) reads one WAV file he names and writes only the
  files above. It refuses while the app runs (a lock the app holds for its life, and with the
  app's own folder a running copy by bundle id), every flag must have a value (so a missing
  `--data-dir` value can't fall back to the real folder), it starts no audio, driver ping or UI,
  and it logs no name.
