# Promostrat fork: changes from upstream

Upstream: https://github.com/ilirhushi/mac-voice-isolator (remote `upstream`, fetch-only).
Baseline: tag `baseline-upstream-v1.1.0` (upstream `18fa327`). Fork version lives in `VERSION`.
The driver is unchanged from upstream except where noted (heartbeat in 1.3.0, the mic name in the Solo rebrand); every other change below is in the app or the scripts.

## 1.7.1 (17 Dec 2026): his main training lives in Settings

Caleb, 17 Dec 2026 (replacing his 15 Dec ruling that the panel's dropdown holds "Retrain my
voice…"): "The only time it should say retrain my voice or train my voice is if it's not got it,
and then the actual training should be in settings." He also found it confusing that his main
30-second training wasn't an item in Settings and couldn't be retrained or deleted there.

- **Panel:** the "Only my voice" dropdown holds only the ways it works and Off. On a mic not
  trained yet the row still shows "Train my voice…". Nothing else in the panel changed.
- **Settings > Voice training:** under each mic, first **My voice (main training)** with its
  quality lines as before, **Retrain…** (the training window on My voice; on the mic in use, else
  "To train or retrain, use this mic.") and **Delete**. Delete asks inside the window (no modal
  alert): "Only my voice stops removing other voices on this mic until you train it again. Your
  speaking styles on this mic are kept, but not used until then." (and, on the last trained mic,
  "Only my voice turns off until you train again."). The training window's "Delete training for
  this mic" asks the same question first. Then the speaking styles as
  before. The mic in use without training shows **My voice: not trained** with **Train…**; a
  connected mic whose training was deleted still lists its kept styles ("Kept, but not used until
  My voice is trained on this mic.", no Record… until then).
- **Delete removes only that mic's training:** its recording, that recording's profile in
  `profiles-titanet-small/` and that recording's own orphaned 1.6.x profile at the top level
  (as a colleague's delete already did); never another mic's files, another recording's 1.6.x
  profile, his styles or colleagues. One place names and removes these files
  (`VoiceSampleFiles`, `VoiceTraining.swift`, with `VoiceProfileStore`'s own profile path);
  the recording is read and hashed once, and a profile check still running for it is stopped
  before the files go (as on a retrain). What follows is decided in `VoiceTrainingDelete.effects`:
  the mic in use loses its sample only if it's the one deleted, and Only my voice switches off
  only when no mic is trained any more, as the training window's delete always did.
- **Copy:** the styles' "i", the "voice sample could not be loaded" warning, the colleague
  "can't be compared" lines and the Level gate caption point to Settings → Voice training instead
  of the panel's Retrain my voice.
- Tests: `Tests/voice_training_test.sh` (new: `VoiceTrainingDelete.effects` and the source checks
  that the controller and `VoiceSampleStore.delete` use it and forget first; the delete in a temp folder takes only that mic's
  recording and its two profiles, styles, colleagues, another mic and another recording's 1.6.x
  profile stay; no-op deletes touch nothing; which mics Settings lists), `Tests/solo_text_test.swift`
  (the new words, no "Retrain my voice"), `Tests/solo_render_test.sh` (guards: no Retrain or delete
  in the panel row, no modal alert; new renders `settings-delete-confirm`, `settings-training-deleted`,
  `settings-delete-confirm-other-mic-trained`, `enrollment-delete-confirm`, `panel-training-deleted`).

## 1.7.0 (17 Dec 2026): TitaNet-small voice matcher and speaking styles

From the 17 Dec offline tests on his own clips (`docs/ideas.md`, "Voice match robustness"): the
speaker gate let through only 70% of his speech when he mumbled, chewed, sounded tired or drank
(normal 98%, mumbling 30%). Plan and rulings: `docs/superpowers/plans/2026-12-17-voice-match-1.7.0.md`.

- **New voice matcher:** NVIDIA NeMo TitaNet-small (`speaker-titanet-small.onnx`, Apache-2.0)
  replaces WeSpeaker ResNet34. About a quarter of the CPU per 1 s match; same colleague leak; no
  timing constant moved, so latency is unchanged. Its own thresholds (`SpeakerModelSpec`): his
  training's low tenth minus 0.10, between 0.35 and 0.40; first match with colleagues 0.22; veto
  margin -0.05 and the 2-window lapse as before. A model or profile of the wrong size is refused
  loudly (never a silent "not you"); the missing-model line is logged once per run.
- **Profiles per model, rollback kept clean:** profiles now live in `profiles-titanet-small/`.
  1.7.0 never reads, writes or deletes the 1.6.x top-level profiles (only a deleted colleague's
  orphaned one, as before), so installing 1.6.3 again finds its own files. On first launch his
  training is re-checked first, then the colleagues, then the styles, in the background, behind
  the existing "Checking your voice training on this mic" warning; the log says
  "voice training check on <mic> (… ms): … (TitaNet-small; the 1.6.x profile is kept for rollback)".
- **Speaking styles** (Caleb, 17 Dec 2026): the training window ("Retrain my voice…"; the panel
  row is unchanged) gets a **What to record** menu: My voice (as before), then Dictating,
  Mumbling, Chewing, Tired, Drinking, Dictation bursts, ticked once recorded; 30 s each, same
  meter, re-recording replaces. Settings > Voice training lists each mic's styles ("4 of 6
  recorded"; In use / Checking… / Not used with a plain reason) with Delete. His score per window
  is the best of his training and his styles in use; a style counts only from 0.42 (ruling R13:
  without that bar styles let untrained voices through 4.6-12.9% of the time), and his training's
  threshold decides. A style is used only if it is at least 0.45 like his training and neither
  credits a colleague nor is muted by one (2% each); on a clash the style is dropped and the
  colleague kept. Colleagues are vetted against his training alone, so styles never change which
  colleagues are used. All six on by default.
- **Storage:** `voice-styles.json` and `voice-style-48k-<mic hash>-<kind>.f32` (owner-only, never
  starting `other-voice-`, so 1.6.3's clean-up sweep can't remove them; tested against 1.6.3's own
  code from git), profiles in the model folder.
- **Import:** `--import-voice-style <wav> --style <kind> (--mic-name|--mic-uid)` and
  `scripts/import-voice-styles.sh "<folder>" --mic-name "<mic>"` (the recorder's six clip names;
  refuses while Solo runs or Raycast dictates; opens Solo again).
- **Session-ended line:** ", voice match median 0.48 over 212 windows (186 as you), matched as:
  training 64%, mumbling 21%, tired 15%" when the speaker gate ran (style kinds only, never a
  label). The replay report uses TitaNet, includes his styles in the speaker gates and the
  who-is-speaking labels, and says "Reinstall the app" when the bundled matcher is missing.
- Tests: `Tests/voice_styles_test.sh` (store, rollback probe, import arguments, summary, reasons),
  `Tests/voice_style_import_test.sh` (the CLI on synthetic voices, the script with a stub app),
  `Tests/speaker_model_test.sh`, `Tests/voice_gate_test.sh` (incl. a gate replaced mid-session and
  a wrong-size model refused), `Tests/other_voices_test.swift`, `Tests/solo_text_test.swift`,
  `Tests/solo_render_test.sh` (six new training-window renders).

## 1.6.3 (17 Dec 2026): slow Raycast no longer switches the F18 tail-saver off

From Caleb's logs of 16-17 Dec: Raycast's transcription became slow, and its dictation indicator
stayed up 5-20 s after a stop while it finished (Raycast's own log: stop, "Dictation stop timed
out" 5 s later, completed 8 s later). Solo's check 1.5 s after a held stop took that for "Raycast
ignored the F18" and passed F18 straight through for the rest of the session, so every later
dictation lost its last words again.

- **Watched, not judged at 1.5 s:** an indicator still up 1.5 s after the held stop is now
  watched once a second. Raycast responded if it goes away by itself within 60 s; only an
  indicator up for the whole 60 s switches the tail-saver off. Not known (no fresh sighting) still
  never switches it off; it ends the watch, logged so the window can be tuned ("Raycast's
  indicator no longer known 12.0 s after the held stop; stopped watching"). Slow Raycast shows in
  the log: "F18 stop: Raycast still finishing after 1.5 s; watching", then "Raycast finished 8.5 s
  after the held stop".
- **A press of his during the watch passes straight through** (review fix I1): while Raycast's
  indicator is still up after a held stop, "indicator up" can't tell a stop from a new start, so
  F18 pressed then is never held (its repeats and release pass too; logged once per watch: "F18
  pressed while Raycast was still finishing: passed straight through"). The watch then can't
  switch the tail-saver off and only follows the indicator until it goes away; every press until
  then passes too. So if Raycast really ignores a held stop and he keeps pressing, his presses
  reach it as they would without Solo, instead of each being held and lost; a press meant to
  start a new dictation is never mistaken for a stop. If the indicator is already gone when he
  presses, Raycast has finished: the watch ends and the press is decided as usual.
- **Off and on retries:** turning the F18 setting off and on clears a "Raycast didn't respond"
  switch-off (before, only quitting Solo did); Settings says so.
- Tests: `Tests/dictation_key_test.swift` (up at 1.5 s and gone at 8 s: no switch-off and the
  next stop is held; up the whole window: switches off once, at 60 s; not known: never; a press
  while the indicator is up passes and the watch then never trips; the review's probe of a press
  every 5 s for 180 s with the indicator always up: 1 held, 36 passed (was 37 held); off and on
  re-arms), `Tests/dictation_key_tap_test.swift` (the same on the tap's own thread with short
  windows, including the logged lines; the watch polls once a second, not every 5 ms).

## 1.6.2 (16 Dec 2026): the real mic closes again after an app-only install

From Caleb's log of 16 Dec: after installing 1.6.1 app-only (no audio restart) the log said "apps
listening to the virtual mic: unknown", the real mic stayed open for two hours and the green status
couldn't name the listening app.

- **Listening apps from macOS when the driver can't say:** the driver's own count of listening apps
  read back empty after the app-only install (likely macOS dropping the driver's custom property
  when the driver removes and re-adds the device; the driver is unchanged). Solo now uses macOS's
  list of apps reading its mic on its own whenever that list is known (macOS 14+), so the mic
  closes when nobody listens and the green status names the app. Only when neither can say does the
  mic stay open as before. Losing and regaining the driver's count are each logged once ("virtual
  mic: driver listener count unavailable; using macOS's list of reading apps"). Tests:
  `Tests/mic_demand_test.swift` (all four combinations).
- **Zoom and Google Meet named:** from Caleb's live test the same day. The green status said
  "zoom.us listening" for Zoom and plain "Listening" for Google Meet in Chrome (Chrome's audio
  helper isn't a running app macOS can name). It now says "Zoom listening" (a friendly name by
  Zoom's bundle id) and "Google Chrome listening" (a reader macOS can't name is named after the
  outermost app its program sits in). Solo itself and system processes outside any app stay
  unnamed. Tests: `Tests/mic_demand_test.swift`.
- **Review fixes (Tier A review GO):** Solo follows the virtual mic to a new device ID on every
  device change, so its listeners can't stay on a dead ID; the "driver listener count unavailable"
  log line is written again when its source changes. Installed app-only 16 Dec 14:58: the real mic
  closed at once (no app listening).

## 1.6.1 (16 Dec 2026): switch-overs aren't "Mac busy", who is listening, app-only install

From Caleb's log of 16 Dec (switching Solo off lit "Mac busy") and his choices that day.

- **Switch-overs aren't "Mac busy":** switching Solo, Only my voice, its mode or the noise filter
  (or loading new voice training) plays the raw mic for a moment while the processing rebuilds. That
  is now counted and logged as a switch-over ("switch-over: 0.4 s passed unfiltered (raw mic) while
  Solo switched off") and never raises the "Mac busy" caption or the too-busy warning. Real lateness
  still does: the switch-over ends where the new processing's audio is back, at the latest 1 s past
  the newest mic audio, and never runs longer than 3 s from the start of a switch, so a stuck rebuild
  or switching back and forth can't hide a busy Mac. A change that rebuilds nothing (the output gain,
  the latency, the other-voices list) isn't a switch-over at all. The log names a gate only when one
  actually started (not with no voice trained). Tests: `Tests/chunk_pump_test.swift` (including
  two separate stalls counted as two busy stretches, and a slow first chunk after a switch),
  `Tests/fail_open_test.swift`.
- **Who is listening:** the panel's green status says "Ready" with the mic while no app uses Solo,
  and "Raycast listening" (two apps by name, three or more as a count) from macOS's list of apps
  reading Solo's mic. An app macOS can't name yet (still launching) is looked up again a second
  later, five times at most. Tests: `Tests/mic_demand_test.swift`, `Tests/solo_text_test.swift`.
- **App-only install:** `scripts/install.sh --app-only` replaces just Solo.app: no driver copy, no
  audio restart, no password. It keeps the check that `/Applications/Solo.app` is ours, the Raycast
  guard and the wait for the old app to quit, and refuses if no driver is installed.
- **Install always builds:** `scripts/install.sh` (both ways) now runs the build every time before
  changing anything, and refuses unless the built app's version is the one in `VERSION`, so it can
  never install an older build left in `build/`. When the old app won't quit it says "Solo was asked
  to quit but is still running; nothing was replaced." Test: `Tests/raycast_guard_test.sh` (runs a
  sandboxed copy of the installer with every changing command stubbed).

## 1.6.0 (15 Dec 2026): Solo rebrand (names, icons, panel and Settings look, installer guard)

Caleb's decisions (docs/ideas.md, 15 Dec 2026). Only names he sees change: bundle id, executable,
Application Support folder, driver UID and bundle, log subsystem and Swift targets stay as they were,
so permissions, settings and voice training carry over.

- **Names:** the app is "Solo" (`Solo.app`, Info.plist name and display name, mic permission text,
  error and report titles); the virtual mic is "Solo Microphone (Isolated)" (driver device name
  only; the app finds it by UID). README title "Solo - Voice Isolation Utility", upstream credit kept.
- **Installers:** install, release install and uninstall remove `Mac Voice Isolator.app` and
  `Voice Isolator.app`, install `Solo.app`, and quit the app by bundle id (only if it's running).
- **Installer guard:** `VoiceIsolator --raycast-dictating` (exit 0 not dictating, 3 dictating,
  2 couldn't tell) answers with the F18 tail-saver's own rule (`RaycastHUD.isIndicator`) before any
  driver ping or UI. All three scripts ask it right after the password prompt and before anything
  changes, and refuse on anything but 0 (a binary without the flag, or a check taking over 10 s,
  also refuses). Test: `Tests/raycast_dictating_test.swift`.
- **Launch at login:** moved to the app's new location only when it is on, the recorded copy no longer
  exists and the app runs from /Applications (`LoginItemMove.swift`, `Tests/login_item_move_test.swift`).
- **Installers refuse** to touch a `/Applications/Solo.app` that isn't ours (other bundle id), and re-check
  Raycast right before restarting audio and before quitting the app (`scripts/raycast-guard.sh`,
  `Tests/raycast_guard_test.sh`).
- **Panel and Settings look** (option 1, native macOS + Solo green): grouped cards with row icons, explanations
  behind an "i", warnings inline; "Only my voice" is one row with a pill (its modes, Off, Retrain my voice…) or
  "Train my voice" on an untrained mic (Caleb's ruling); Background noise a switch; a cog for Settings; "Solo -
  Voice Isolation Utility" and About Solo in Settings. Off-screen renders via `--render-ui <dir>`
  (`UIRender.swift`, never starts audio, the driver ping or a window); `docs/design/renders/chunk2/`.
- **Icons:** app icon 1C redrawn as vector CoreGraphics (`tools/make_icon.swift`, replaces
  `make_icon.py`), simplified at 16 and 32 px; Solo green `#0EF9BE`. Menu bar glyph drawn in code
  (`MenuBarIcon.swift`), three variants behind one constant (default wave in a circle), template,
  red on alert, SF Symbol fallback. Previews: `docs/design/renders/chunk1/`.

## 1.5.0 (15 Dec 2026): other voices to reject; stricter first half-second

Caleb's request: train the colleagues who talk near him, so a voice closer to theirs than to his
is kept out. Evidence (15 Dec, his office audio, the app's own gate code): with the Speaker gate,
a colleague beside him leaked about 1 s per 35 s, mostly from one voice match window just over his
0.433 threshold; with the colleagues as "other voices" that leak went to 0.00 s per 35 s, measured
with each colleague talking alone (with him talking too, see "Replies" below).

- **Rule** (`GateRules.voiceMatch` and `GateRules.step`, used by the live gate and the replay
  report): a voice match window counts as him only if his similarity is at or above his personal
  threshold **and** no more than 0.05 below the best other voice's (`otherVoiceMargin` = -0.05:
  a colleague must be at least 0.05 closer than he is to win). A constant, not a setting.
- **His words come first once he is talking** (controller ruling): once a window of a stretch has
  counted as him at his own threshold, a colleague stops it only by winning 2 windows in a row
  that cleared his threshold (`confirmationLapseWindows` = 2; one mixed window while both talk
  can't cut him); his own below-threshold windows stop it as in 1.4.2. On the review's synthetic
  overlap bench this protected him strongly (colleague 3 dB under him at margin 0: 88% -> 62%
  of his speech kept without it). On his real recordings (RESULTS-turns.md) it equals a never-
  lapsing confirmation on overlap (his speech kept 89/79/59% with B at -6/-3/0 dB, against
  87/76/59% with the plain veto) and costs nothing in first words (5 of 68 starts lose 100 ms or
  more, 25 ms mean).
- **Replies:** a never-lapsing confirmation let a colleague who scores like him and replies
  inside the 400 ms hold pass as if nobody were trained (synthetic bench: 82.6% of the reply,
  44.3% with the lapse after 2). On his real recordings, B replying after 150 ms: 30% of the
  reply passes with the lapse, as with the plain veto (1.4.2: 34%). **Not fixed by any veto
  rule, 1.4.2 included:** about 1 s of a colleague's reply with no gap still passes (B: 10.7 s of
  29.8 s over ten replies), because the 1 s match window still holds his speech, plus the 300 ms
  look-ahead and the 400 ms hold. A shorter window or hold would be the lever, at a cost to his
  first words (not done).
- **Margin evidence** (his real recordings, colleague B mixed over his holdout): his speech kept
  89% / 84% / 87% (1.4.2 / margin 0.00 / -0.05) with B 6 dB under him, 79% / 76% / 76% at 3 dB
  under, 59% / 57% / 59% at the same level; B alone leaked 0.98 s per 35 s with no colleagues
  trained and 0.00 s with B trained, at both margins. Most of what overlap costs him is already
  in 1.4.2 (his own match drops when another voice is mixed in), not the veto. The earlier claim
  that "none of his speech was cut" held only for his solo speech at the tuned margins (-0.02,
  -0.12); it is withdrawn.
- **Fewer first words doubted when colleagues are trained:** the first voice match of each new
  phrase (a shorter, lower-scoring snippet) needs 0.30 instead of his threshold while other voices
  are trained; the colleague veto still applies. A phrase opened only on that lower bar has **no
  hold**: if the next window isn't him, it closes at once, look-ahead included. On his real
  recordings: his first-word loss 63 -> 25 ms per start (14 -> 5 of 68 starts losing 100 ms or
  more; real starts 2 -> 0 of 8); an untrained visitor's leak 0.98 -> 1.23 s per 35 s (1.97 s if
  the hold were kept). With no other voices, unchanged.
- **No other voices trained = 1.4.2 apart from the 9 dB onset below:** the rules reduce to 1.4.2's
  (pure test on a sweep), and the gate's output was bit-identical on synthetic files to the
  7cba1ea gate with the same onset setting.
- **Panel readout:** "Voice match 0.49 · closer to Colleague 1 · gate closed" when a colleague
  won (names over 12 characters shortened); "you (first check)" for a phrase open only on the
  lower first bar; "gate closing" while the gate plays out his last words after a match that
  wasn't him (it never says "not you · gate open").
- **Guard: a colleague recording that is mostly him is never used.** Main check: a profile with a
  similarity of 0.75 or more to his own is refused (synthetic bench: same voice 0.98, 60% and 40%
  him refused at 0.83+, 30% him 0.747 is used; with the confirmation rule its harm measured small,
  96.4% / 88.3% of his speech kept with a colleague 6 / 3 dB under him, against 96.9% / 88.3%).
  Backstop: his own 1 s training windows (now kept in his voice profile, with each one's
  leave-one-out score) are scored against the colleague's profile with the gate's rule; more than
  2% vetoed refuses it (it never fired on the bench). Also refused: a profile rated poor, and
  anything on a mic without his own checked training. Settings, the
  training window, the import and the log say which (never "sounds like you" when it wasn't
  compared). His voice profile format moved to version 2, so it is rebuilt once after install
  (a few seconds in the background; the gate waits for it, saying so, as for a new training).
- **Cost:** the other voices' profiles are built once (in the background, cached); per voice
  match window the gate adds one cosine per other voice into a preallocated buffer (no
  allocation on the processing thread). Measured on the synthetic bench with 2 other voices: about
  2.0 µs per window (3.8 to 5.2 µs before the buffer was preallocated) against about 60 ms for
  the window's embedding (under 0.01%), so no added latency. The session summary logs the measured figure. Training, deleting or a check finishing
  swaps the colleagues into the running gate without rebuilding it, so a dictation in progress
  and the voice filter carry on.
- **Settings > Voice training > Other voices to reject on <mic>:** the list for the mic in use (up
  to 6, counting ones not in use; Settings says so), each with a name he can edit (saved on Enter
  or when he clicks away; one line, control characters removed; default "Colleague 1"...; stays on
  the Mac, never logged), how well its training recognises them, whether it is in use and its
  likeness to him, and Delete. "Train another voice..." opens the training window in colleague
  mode: 30 s on his mic, the colleague talking normally from where they sit or stand (not into
  the mic), him silent. The recording is checked before it is stored: one with too little speech
  is not kept. A level floor of -54 dBFS RMS instead of his -46 (a colleague reaches the mic
  about 10 dB quieter). Only the speaker gates use them; Settings says so on other modes.
- **Storage:** next to his training in `~/Library/Application Support/VoiceIsolator/`, every
  file owner-only from its first byte: `other-voices.json` (id, a hash of the mic's UID, name,
  date, recording fingerprint), `other-voice-48k-<id>.f32` (raw 48 kHz float, like his) and
  `other-voice-profile-<fingerprint>.json` (never the same name as his own profiles). Delete
  removes all three. A list that exists but can't be read refuses every change (it is never
  treated as empty) and Settings says so; changes to the list are made under a file lock
  (`other-voices.lock`); at launch, recordings and profiles the list doesn't name are removed
  (count logged). Nothing leaves the Mac.
- **Replay report:** the speaker gate configurations use the mic's usable other voices as live,
  and the report says how many were trained and used and how many windows they vetoed.
  Who-is-speaking labels still use his voice match alone.
- **Log** (never the names): "other voice 2 recorded / trained / checked / deleted / not saved",
  with quality, likeness and whether it is in use; "only my voice: Speaker gate ready, 2 other
  voice(s) to reject"; the session summary adds "other voices 2: vetoed N voice match windows
  (check x µs per window)" when used.
- **Command-line import** (so the colleague recordings already made on his mic needn't be made
  again): `"Mac Voice Isolator.app/Contents/MacOS/VoiceIsolator" --import-other-voice <file.wav>
  (--mic-name <name> | --mic-uid <uid>) [--label <text>]`, `--list-mics` for the names. 48 kHz mono
  WAV only; the same checks, profile, guard, storage and limit as the training window; uses the
  whole file up to 60 s (the window records 30 s) and never applies noise removal. Prints the
  quality and whether it is used; exits 0 when in use, 3 when saved but not usable, 64 on a bad
  argument (every flag needs a value), 65 on a bad or unusable file (nothing kept), 74 when the
  list can't be read, 75 while the app runs. The app holds `app-running.lock` (shared) for its
  whole life and the import needs it exclusively, so neither can write beside the other. An app
  started during an import waits for it in the background, up to 30 s, with other voices unused
  and Settings saying so; if the import is still running then, other voices stay off for that
  session (logged, and said in Settings). A lock file that can't be opened is logged as that. With the app's own folder (compared by file identity,
  not path text) a running copy of the app is refused too; that also covers 1.4.2, which doesn't
  hold the lock. It runs before the app starts anything: no driver ping, audio, window or menu
  bar item; its log lines are flushed before it exits. `--data-dir <folder>` writes (and logs)
  there instead (tests only).
- **Stricter first half-second (controller ruling, applies to everyone):** before the first voice
  match of a fresh stretch of speech, the Speaker gate now passes audio within **9 dB** of his
  trained speech level (was 12; `GateRules.onsetWindowDB`). On his real dictation (8 phrase
  starts) and a 35 s holdout (68 starts), 9 dB lost 0 ms of his first words at his normal level
  (his starts sit +0.2 to +9.6 dB against the training, the quietest -2.8 dB), and it roughly
  halves onset leakage from quieter colleagues (A 281 to 143 ms per start, B 269 to 157). If he
  starts 9 to 12 dB below his training level, those first words now wait for the voice match.
- Tests:
  - `Tests/other_voices_test.swift` (pure): the rule (no other voices = 1.4.2 on a sweep, a
    colleague who wins closes, the margin at -0.05 / 0 / +0.1 / -0.1); the stretch rules (1.4.2's
    transitions; one colleague window can't close a confirmed stretch, two vetoed in a row lapse
    it, at K=2/3/0; his own low score still stops it; a lowered first match closes at once if the
    next window isn't him); the readout never says
    "not you · gate open"; the onset at 9 dB; the guard (2% boundary, 0.75 boundary, poor, no
    profile of his, size, a 30%-him profile refused); labels (one line, no control characters);
    the import's arguments (`--data-dir` without a value is an error); the store (round trip,
    rename, delete with its profile, owner-only files, no mic UID in clear, mics kept apart, the
    cap, an unreadable list refuses changes, a failed list write leaves no recording, four
    parallel writers lose nothing, the sweep, the app-running lock). 22 of 22 mutants killed.
  - `Tests/voice_gate_test.sh` (the real VoiceGate and models, synthetic `say` voices, about 1.5
    min): a trained colleague is shut out (76% -> 1% open); his own speech isn't vetoed; with the
    colleague talking over him 3 dB quieter the gate keeps what it keeps without colleagues (fails
    on the review-time behaviour: 87.7% -> 70.7%); the Level gate's output is identical with
    colleagues; colleagues swapped into a running gate equal a rebuilt one; on real profiles the
    guard uses the colleague and refuses a recording of him; with no colleagues the speaker gate's
    output is byte-identical to the 1.4.2 gate (built from commit 7cba1ea with the onset at 9);
    turn-taking with 150 ms gaps: the colleague's replies drop from 86.9% to 68.2% passed (fails
    with the lapse switched off: 86.9%), his own turns 99.7% -> 97.6%.

## 1.4.2 (15 Dec 2026): "dictating" means Raycast's dictation indicator is up

- **Live finding:** the hold worked ("F18 stop held 640 ms (audio delivered)" at 13:56:36), but
  the check 1.5 s later ("F18 sent but the app kept listening") switched the feature off wrongly.
  Raycast keeps reading the virtual mic for a minute or more around a dictation (it read through
  two dictations and the gap between), so "an app reads the mic" can't tell dictating from not,
  for the stop decision or for the check.
- **Ground truth:** while Raycast dictates it shows one small on-screen window at window layer
  101, 120 x 36 pt (10 x 10 for a moment as it appears); sampled live: up 13:58:34.237, gone
  13:58:40.532 after F18; up 13:58:43.807, gone 13:58:50.098 after Enter.
- **New rule:** a press is a stop only when that indicator is up (Raycast's window, matched by
  the process id of `com.raycast.macos`, by owner name if no id is known; layer 101; under 80 pt
  tall), by a poll under 0.5 s old. Otherwise it's a start: passed at once, mic warmed. For 1 s
  after a passed start the next press counts as a stop (until the indicator appears). Unknown or
  stale counts as a start: never held on doubt, so the worst case behaves like 1.3.2.
  `RaycastHUDWatcher` polls the on-screen window list 10 times a second on a utility queue, only
  while an app reads the virtual mic and the F18 tap is on; measured 0.25 ms per look, 0.3% of
  one core. It reads owner, layer and size only, never titles (no Screen Recording permission).
- **Check after a held stop:** the indicator must be gone 1.5 s after our F18. If a fresh poll
  still shows it, the log says "F18 sent but Raycast's dictation indicator is still up" and F18
  goes straight through for the rest of the app session; if it isn't known, nothing changes. The
  1.4.1 "kept listening" check is gone.
- **Safe if Raycast changes:** if the indicator has never been seen after 3 passed starts this
  session, F18 isn't held; logged once ("Raycast's dictation indicator not found; F18 not held"),
  Settings says so and the panel caption reads "F18: goes straight to Raycast (can't see
  Raycast's dictation indicator)". Seeing the indicator later resumes holding by itself.
- **Removed:** the background "is an app really reading?" check and the 1.4.1 cached listener
  answer no longer decide anything for F18. Who reads the virtual mic still decides when the real
  mic opens and when the indicator is watched.
- Tests: `Tests/dictation_key_test.swift` (indicator matching on the live sizes, visible / absent
  / stale / optimistic decisions, the check via the indicator including "not known", the
  never-seen fallback and its recovery), `Tests/dictation_key_tap_test.swift` (the tap with the
  new hooks: absent or unknown passes, never-seen passes and is said once, the check trips only on
  a visible indicator).

## 1.4.1 (15 Dec 2026): F18 stop decided from macOS's answer; panel captions

- **Bug (live, 13:41 on 15 Dec):** every F18 press passed through as a start, including stops
  while Raycast was reading the virtual mic. 1.4.0 decided start versus stop inside the key
  handler from the driver's listener count, and the log shows the driver reporting 0 while macOS
  reported Raycast reading ("driver reports 0 listener(s), macOS reports 1"). Earlier the same
  count stuck at 1. The background check also trusted a driver count of 0.
- **Fix:** the driver's count is no longer used for F18 at all. The key handler reads a cached
  answer that the main thread refreshes from macOS's list of reading processes every time it works
  out who needs the mic (each listener event, and every 2 s while the virtual mic runs). Right
  after a start is passed the answer is "listening" for 4 s (Raycast is about to open the mic), so
  the next press is a stop even before the main thread has seen Raycast; a real "listening" then
  "nobody" ends that early. A stale "listening" (Raycast already stopped) costs only the
  background check: the press is swallowed and F18 sent within about 20 to 50 ms. The background
  check asks macOS only.
- **Panel captions** (Caleb's request): under the status line, one small grey line for F18:
  "F18: holds the stop until your last words arrive", replaced after each held stop by "F18: last
  stop held 0.62 s for your last words" (or "F18: last stop sent at the 2 s cap"); "F18: goes
  straight to Raycast (off)", "(needs Accessibility)", "(Raycast didn't respond)" or "(couldn't
  watch the key)". While the raw mic has stood in for late processing in the last 10 s of the
  session, an orange "Mac busy: passing your mic unfiltered" line above it (not while the red
  busy warning already shows).
- **Accessibility granted after launch** is picked up without a restart: the app listens for
  macOS's Accessibility-change announcement and re-checks 0.3 s and 1.5 s later (and whenever
  Settings opens). On 15 Dec the tap came on at 13:41:10.371, 15 s after launch, with no Settings
  window involved, which fits the announcement path. Each state change is now logged with what
  triggered the check ("checked: macOS announced an Accessibility change", "Settings opened",
  "launch", "setting changed").
- Tests: `Tests/dictation_key_test.swift` (the cached answer: the 13:41 case is held, optimistic
  after a start, lapses after 4 s, a real stop ends it; the panel caption texts; the busy window),
  `Tests/dictation_key_tap_test.swift` (stale "listening" swallowed then sent in under 100 ms;
  the press after a passed start held; the held stop reported to the panel; the cached answer read
  after the press position).

## 1.4.0 (15 Dec 2026): F18 dictation tail-saver

Caleb's request: Raycast dictation starts and stops on plain F18, and audio reaches Raycast about
0.5 s behind his voice (the gate's 300 ms look-ahead, the 80 ms chunk and the cushion), so
stopping right after the last word lost the tail.

- **While the app runs**, an event tap (keyDown/keyUp only, HID level, on its own thread's run
  loop, not the main thread) sees F18 (keycode 79) first. Every other key is returned unchanged
  before any other field is read (Escape is looked at only during a hold). Needs Accessibility
  permission; without it no tap is installed and F18 works as before. Settings > Dictation key:
  "Hold F18 until dictation audio is delivered" (default on) and the permission state with a
  button to the Accessibility pane. macOS asks for the permission once, the first time the
  setting is on (so at the first launch of 1.4.0).
- **No audio-system calls inside the tap's callback** (it holds up every key while it runs, and
  a slow callback gets the tap timed out). The callback reads only the press position and the
  driver's listener count (one property read, under 1 ms):
  - **Start** (the driver counts nobody): F18 passes at once and the real mic opens ("warm-up")
    so the first words aren't clipped; if no app starts listening within 4 s it closes again.
  - Otherwise the press is swallowed and macOS's list of processes reading the virtual mic is
    asked on a background queue (18 ms median here). If nobody really reads (the driver's count
    is often a phantom 1), it was a start: F18 is sent at once (about 20 ms late) and the mic
    warms up.
  - A decision that took over 300 ms cancels the hold and passes the key; a tap timeout during a
    hold cancels it (macOS has already passed that key on), so a second F18 is never sent.
- **Stop** (an app really reads): the press and its release are swallowed; the tap waits until
  the virtual mic's reader has played every mic sample captured before the press (processed or
  the raw stand-in: timeline position = press + the gate's lead), plus a margin, then posts F18
  down and up tagged with its own `eventSourceUserData` value so the tap lets them through. Never
  later than 2.0 s. The press position counts mic frames where the mic callback writes them, so a
  block the feeder holds while resampling is included (a review probe found the first version
  counted one block short in 2.9% of presses). Off and pass-through wait less (no look-ahead).
  Voice filter and noise filter chains (varying chunk length) add a stated 100 ms allowance.
- **Margin** (read from the devices at each session start): the mic's latency, safety offset and
  I/O buffer (sound already at the mic at the press), the virtual mic's output latency, safety
  offset and our I/O buffer, its input latency and safety offset plus one I/O buffer for the
  reading app, and one 4800-frame (100 ms) buffer for the reading app's own speech tap (what
  AVAudioEngine input taps commonly deliver; a stated allowance, not measured). On the MacBook
  Pro with the Hollyland ("Wireless microphone") that read 660 + 512 + 512 + 4800 frames, 135 ms
  (the built-in mic reads 1914 frames, about 162 ms). Logged in each "audio started" line.
  Expected hold at 80 ms chunks with the Speaker gate: about 0.65 s.
- **Did the stop work?** 1.5 s after a held stop is sent, if an app still reads the virtual mic
  (and F18 wasn't pressed again meanwhile), the stop was ignored: the log says "F18 sent but the
  app kept listening", the tap is removed so F18 goes straight through for the rest of the app's
  session, and Settings says "Raycast didn't respond to the held F18; passing F18 straight
  through". Quitting and reopening the app tries again. An untagged F18 within 300 ms of our own
  passes untouched, so a tool that re-posts keys without our tag can't make us loop.
- **Escape during a hold** sends the held F18 at once, then the Escape (re-posted, tagged), so
  the dictation stops (keeping the text) before Escape reaches the app. Other keys typed during
  the hold reach apps before the delayed F18.
- **Repeat presses:** a second F18 press during a hold is swallowed with its release (the held
  stop is still sent: one press, one stop); autorepeat follows its press; Cmd/Opt/Ctrl/Shift+F18
  passes (another shortcut).
- **Fail safe:** no audio session or no mic audio yet: F18 passes at once (never swallowed
  without a sure send). Audio stopping mid-hold sends at once. Turning the setting off or
  quitting sends a held stop first (F18 down only if the key is still physically down, so its
  own release completes it; no orphan release). macOS turning the tap off (timeout, user input)
  turns it back on (logged at most once a minute). Before posting, the app checks macOS still
  lets it post keys (`CGPreflightPostEventAccess`); if not, the log says "F18 could NOT be sent".
  If the app crashes the tap goes with it and F18 reaches Raycast directly, but a stop held at
  that moment is lost.
- **Diagnostics:** one line per held F18 ("F18 stop held 512 ms (audio delivered)" / "(cap
  reached)" / "(audio stopped)" / "(sent early: Escape pressed)"), "F18 passed through: no app
  listening" on starts, the not-responding switch, and the setting's state on change and in the
  diagnostics report. No key content beyond F18 and Escape.
- Tests: `Tests/dictation_key_test.swift` (rules), `Tests/dictation_key_tap_test.swift` (the tap's
  own thread and run loop with a fake tap and a recorder instead of posting: real CGEvent objects,
  never posted; covers the slow decision, timeouts, the after-send check, the echo, Escape,
  stop() flushing, no post permission), `Tests/delivery_position_test.swift` (the delivered
  position against the real queue, timeline, reader and ChunkPump: with margin 0 it becomes true
  in the same reader block that plays the last sample captured before the press, processed or raw
  stand-in, including a block held by the feeder), `Tests/press_position_race_test.c` (three
  threads, 40k presses, none counted short), `Tests/mic_demand_test.swift` (warm-up).
  Mutation check (55 deliberate bugs: the reviewer's 13 and 42 more): 54 caught, all 13 of the
  reviewer's. The survivor (no poll timer started at the hold itself) is equivalent: the macOS
  check's answer starts it about 20 ms later.
- Not verified here: Raycast responding to the synthetic F18, the HID-level tap seeing F18 before
  Raycast's shortcut, and the hold time on his Mac. All need Caleb live.

## 1.3.2 (15 Dec 2026): "Only my voice" holds up on a busy Mac

Caleb's request: Raycast reads the virtual mic live, so processing that is late is lost words.

- **Cause of the steady "dropouts +1" in the log** (every 5 to 40 s at ~25% load, Speaker gate,
  80 ms): the counter is the output side (the virtual mic ran dry). Every ~250 ms of speech the
  Speaker gate computes a voice match, which makes that chunk take 60 to 110 ms (the log's
  "worst 125%", "slow chunks"); the cushion beyond one chunk was 50 ms. Pass-through sessions
  (68 min) had none, so it isn't clock drift. Reproduced headless: 3 dropouts a minute idle.
- **Fail open, never silent:** a new feeder thread puts the raw mic on the output timeline next
  to the processed audio, lined up with the gate's 300 ms look-ahead. When the processing is
  late for a stretch, the virtual mic plays the raw mic there instead of silence, with 5 ms
  fades both ways (from the gate's current level, so a shut gate doesn't click), and goes back
  to filtered audio as soon as it catches up. A colleague may be heard in those moments (Caleb
  accepted this; his words are never lost). Counted and logged: a line at most every 30 s
  ("processing fell behind: 0.4 s passed unfiltered (raw mic) in 1 stretch") and
  "unfiltered under load X.X s" in each "session ended" line; the busy warning in the panel says
  audio may pass unfiltered. The processing thread takes at most the chunks queued when a pass
  starts, so settings, stats, the skip and stop() never wait on a backlog; a backlog over 1 s
  is skipped (the raw mic covers it), and after the queue overflows the thread re-reads where
  its next sample sits from the feeder (`ChunkPump`, `vi_io_model_resync`). Raw mic played
  while the models load at the start of a session is logged as "models loading: the first
  X s passed unfiltered", not as the Mac being busy. Switching from a gate to Off keeps the
  gate's 300 ms lead for the rest of the session, so the audio that was in the gate's delay
  line plays from the raw mic instead of being lost.
  Covers Off, Level gate and Speaker gate with the noise filter off (the defaults). The voice
  filter modes and the noise filter return chunks of varying length, so they keep 1.3.1's
  behaviour (a late chunk is a dropout). Tests: `Tests/output_timeline_test.c` (437 Hz tone, so a
  misplaced raw stretch shows; gate shut through a stall; output gain; cold start; skipped
  gaps), `Tests/chunk_pump_test.swift` (bounded pass, stop, skip, overflow position, gate
  warm-up, gate to Off), `Tests/fail_open_test.swift`. A mutation check (17 deliberate bugs,
  each one the tests must catch) catches all 17.
- **Cushion:** for those modes the virtual mic now plays one chunk plus 120 ms behind the mic
  (was one chunk plus 50 ms, measured in chunk steps), so a voice-match chunk arrives in time.
  At 80 ms that is about 70 ms more delay. While the gate is shut the reader also absorbs a
  slow mic clock in the silence.
- **Real-time scheduling:** the processing thread runs with a Mach time-constraint policy sized
  to the chunk (period = constraint = chunk, computation 50 ms, the kernel's cap) while the gates
  or pass-through run; the feeder runs real-time at 10 ms. Read back from the kernel and logged
  at start and again after 100 chunks ("real-time (period 80.0 ms, ...), priority 97"; if the
  kernel has demoted the thread, which it does after ~1 s of running without a break, the line
  says "real-time requested but DEMOTED"). The gate
  models run on that thread alone (one ONNX thread each, no worker pool: the bench counts no
  extra threads). Not on VoxLock or DPDFNet (heavy, and VoxLock's four ONNX workers can't
  inherit it); those keep user-interactive priority. Model loads run with the policy lifted.
  Not joined to the device's audio workgroup: the processing runs per chunk, not in step with
  the device's I/O cycle, which is what a workgroup is for.
- **Measured** (headless bench, real Processor and output logic, Speaker gate, 80 ms, after the
  review fixes): idle 3 dropouts/min before, 0 after; 8 busy loops 5 dropouts (337 ms silent)
  before, 0 after; 16 user-interactive busy threads 5 (75 ms) before, 0 after; processing
  thread stalled 400 ms three times: 5 dropouts (1.07 s silent) before, 0 after with 1.39 s
  unfiltered; stalled 1.5 s three times: 4 dropouts (4.3 s silent) before, 0 after with 5.7 s
  unfiltered (3 skips). Unfiltered was 0.0 s in every run without a forced stall.
- **Panel strips** (Caleb's screenshot: white strips above and below the panel): the window
  stayed taller than its content after the status line got shorter while the panel was open
  (new in 1.3.1). The panel now fits its window to the content, top edge fixed, never below
  the content's own ideal height, once per content height and at most 3 times each time the
  panel shows, so a fit can't feed itself (`PanelFit`, `Tests/panel_fit_test.swift`), and logs its window and view hierarchy once at the
  first show after launch. **Unverified** until the panel is opened on his Mac; the log's
  "panel dump" and "panel:" lines say what the window was and whether the fit held.
- **Off says so** (Caleb's request): with the switch off, the panel's status line reads, in
  blue, "Off: <mic> passes through unchanged".
- **Mic wakes reliably when Raycast starts listening** (Caleb saw silent dictations until he opened
  the panel). The driver's listener count can stick at 1, and on his Mac macOS's per-app
  notifications didn't arrive either (12:30:44, caught with a reader log). The app now also
  watches the virtual mic's "running somewhere" flag, checks it twice a second as a backstop,
  and re-checks every 2 s while it's on; macOS's list of reading apps still makes the decision.

## 1.3.1 (15 Dec 2026): mic on while the panel or Settings shows

- **The mic opens while the menu bar panel or the Settings window is showing** (Caleb's request), so
  the Mic in meter, Clipped flag and live voice-match readout work while he adjusts his mic gain.
  Visibility comes from the hosting window (occlusion, key and close notifications;
  `WindowVisibility.swift`), not SwiftUI onAppear. Opens at once; closes 1 s after both are hidden
  (`PreviewHold`), then the mic closes as before if no app listens. The panel says "Mic on to show
  levels (closes with this panel)".
- **Preview audio is never kept for the replay report:** raw audio is collected only while an app
  listens to Voice Isolator Microphone (`MicDemand.collectsDictation`), so a preview-only session
  adds nothing, and dictation that starts or stops with the panel open keeps only the dictation
  part. This also stops collecting the training window's level preview (its recording was never
  kept). The session line in the log says "preview only" for such sessions.
  Test: `Tests/mic_demand_test.swift`.

## 1.3.0 (10 Dec 2026): mic hidden while the app is closed; better training; honest report

- **Voice Isolator Microphone only exists while the app runs** (Caleb's request; first change to the
  driver). The app pings the driver every second through a settable custom property on the plugin
  object (`'viHb'`, goodbye `'viBy'`); after 5 s without a ping (uptime clock, so sleep doesn't count)
  the driver removes the device, so apps fall back to their next mic. A goodbye only ages the last
  ping (1.5 s grace) so a second app copy quitting can't pull the mic from the running one. The
  listener count is cleared across removal. App Nap is off for the app so the ping keeps time.
  Driver tests: `Tests/heartbeat_policy_test.cpp`, `Tests/driver_heartbeat_test.cpp` (loads the built
  driver with a fake host). Live on the MacBook Pro: present while running, gone 3 s after quit and
  within 7 s of `kill -9`, back on relaunch, recording works after re-add, coreaudiod unaffected.
- **Mic meter:** target zone (−12 to −6 dBFS), 2 s peak hold, red "Clipped" for 3 s at ≥ −1 dBFS;
  session summary logs the peak and clipping.
- **Voice training:** 30 s with a longer script; the reference is the average of 1.5 s windows of
  speech; a quality score (good/fair/poor) after training and per mic in Settings; level advice
  (too quiet / clipped). The speaker threshold is personal: 10th percentile of his own windows
  minus 0.10, clamped to 0.35–0.45. Profiles are built off the processing thread; until ready, the
  panel says loudly that other voices aren't being removed.
- **Live readout** in the panel: voice match score, you / not you, gate open or closed.
- **Replay report:** warns at the top and gives no best setting when the voice match can't separate
  the speakers (over a third of stretches within ±0.10 of the threshold, or medians under 0.25
  apart, or only one group); always prints the threshold and training score. Dictation recorded
  while a report runs is kept.
- Meter timer runs only while audio runs: idle 0.0% CPU, 0 idle wake-ups (measured).

## 1.2.0 (10 Dec 2026): replay report and voice gates

- **Replay report** (Settings): collects the newest 2 minutes of raw dictation audio on disk
  (`.rc.dat`, owner-only); at 2:00 "Create replay report..." saves a folder with `report.md`
  (comparison of modes, advice, diagnostics) and `raw-audio.wav`. Spec: `replay-report-spec.md`.
  Optional Parakeet transcription via `scripts/fetch-replay-models.sh`.
- **Default isolation is the Speaker gate** (controller ruling, 10 Dec 2026, on the synthetic
  replay: 0 colleague words leaked vs 72, speech untouched, ~20% of a core while talking).
- **Phantom listener fix:** the driver's listener count could go stale and keep processing
  running for hours; the app now trusts macOS's list of processes reading the virtual mic
  (macOS 14+), logs disagreements, and re-checks 0.3 s and 1 s after each change.
- **Plain icon:** always the waveform circle, red when something needs attention.
- Menu panel height follows its content again (upstream's fix, lost when Settings moved).

- **"Only my voice" has four ways to work** (new setting "isolation", picked in the menu panel
  under the toggle, one plain caption each; default Speaker gate):
  Voice filter (VoxLock, as before) · Level gate · Speaker gate · Speaker gate + voice filter.
- **Voice gates** (`VoiceGate.swift`, one implementation used live and by the replay report):
  300 ms look-ahead so the gate is open before the first word, 400 ms hold after speech,
  10 ms fades. Level gate: 200 ms level within 6 dB of his trained speech level (the brief's
  12 dB let colleagues 15 dB quieter through on the bench) and the Silero speech detector.
  Speaker gate: speech detector plus a WeSpeaker voice match of the last 1 s every 250 ms,
  only while speech is heard; the first 0.5 s of fresh speech is let through if it's within
  12 dB of his level, then the first voice match corrects it. Speaker gate + voice filter runs
  VoxLock only while the gate is open, restarted fresh at each opening.
- Silero VAD and WeSpeaker ResNet34 now ship in the app (`fetch-deps.sh`, checked by
  `build.sh`); the replay report uses the bundled copies, Parakeet stays an optional download.
- **Launch race fixed:** the processing thread waits for a preload in flight instead of loading
  VoxLock a second time. Only the models the chosen mode needs are preloaded; his voice
  reference for the gates is computed once per training sample (~1 s) and kept.
- Replay report: configurations are now current settings, isolation off, Level gate, Speaker
  gate, Speaker gate + voice filter (and Voice filter if not current); the 80 ms and
  noise-toggled runs are gone. New columns: first words lost after a pause, gate open time,
  measured CPU per config.
- Session summary line includes the mode and, for gates, the share of time the gate was open.
- Measured on the synthetic bench (M1 Pro, busy Mac): in silence every gate mode costs about 1%
  of one core (the voice filter 300%); over a talking scene the level gate costs 1%, the speaker
  gate 20%, speaker gate + voice filter 170 to 180%, the voice filter 240 to 310%. All gate modes let
  0 of 168 colleague words through, where the voice filter let 72 through; every mode kept all 10
  sentence-opening words.

## 1.1.2 (10 Dec 2026)

- **Voice training per microphone** (Caleb's design). Each mic keeps its own recording; switching to
  a mic with no training is fine unless "Only my voice" is on, in which case the icon turns red and
  the panel says to train that mic. Falling back to another mic is no longer a warning on its own.
  Upstream's single sample is moved to the chosen mic on first launch.
- **Red icon instead of a hazard symbol:** the usual icon, drawn red, whenever something needs you.
  Warnings in the panel are red too.
- **Diagnostics in Settings:** Copy diagnostics, Save diagnostics... and Save full log... (Markdown):
  setup, current status, which mics are trained, and the log. The log is a local file
  (`~/Library/Application Support/VoiceIsolator/diagnostics.log`, owner-only, 2 MB then one rotation)
  so it survives restarts. Each dictation gets a one-line session summary (length, mic, first-audio
  delay, average and worst load, slow chunks, dropouts, filter state); 5-second lines only appear when
  something went wrong. Voice training logs its level and peak, to judge mic gain.
- The thread-priority raise is now known not to reach ONNX Runtime's workers (they aren't plain
  threads); kept only until the log review, then removed or replaced.

## 1.1.1 (10 Dec 2026)

- **Models stay loaded between uses** (`ModelCache` in `Processor.swift`). The app closes the real
  mic whenever nothing listens to the virtual mic, and upstream reloaded VoxLock (~0.9 s on an
  M1 Pro) on every reopen, clipping the start of each dictation. Models now load at launch and are
  kept for the life of the app (~165 MB of memory, no CPU while idle).
- **VoxLock uses up to 4 threads** (half the cores, capped at 4) at every latency setting. Upstream
  used 1 thread at 40 and 80 ms, which needs 140% of real time on an M1 Pro.
- **No more silent pass-through.** An orange warning line (and a warning menu bar icon) shows when
  "Only my voice" is on but not filtering (model or voice sample failed to load), when processing
  falls behind real time, and when the chosen mic is missing and another is being used. It clears
  itself when the problem goes away.
- **Local diagnostics:** every 5 s while audio runs, one line with load, dropouts and overflows goes
  to the macOS unified log (nothing leaves the Mac). Read it with
  `/usr/bin/log show --last 10m --predicate 'subsystem == "agency.prompt-digital.VoiceIsolator"'`
  (use the full path: zsh has its own `log` command).
- Voice sample file is written owner-only (`0600`).
- `fetch-deps.sh` refuses a libASPL checkout that isn't the pinned commit.
- `uninstall.sh` also resets the microphone permission and reminds you about Launch at login.
- Version shown in Settings; `build.sh` stamps it from `VERSION`.
- **Idle CPU 31% to 0.1%.** Upstream re-published meter values 15 times a second even when unchanged,
  and the menu bar item redrew each time. Values are now published only when they change, and the
  menu bar icon has its own small model.
- **Menu bar icon at the same size as other apps' icons** (16 pt, medium weight).
- **Models unload after 1 hour unused** and reload on next use (Caleb's choice).
- **40 ms more output cushion**, so short CPU spikes don't empty the virtual mic.
- **Worker-thread priority raise** (`vi_threads_boost_new`): raises ONNX Runtime's threads to the
  audio thread's priority band. Unverified: it found 0 threads in the latest runs.
- **Developer ID signing option:** `build.sh` signs with the certificate in `CODESIGN_IDENTITY` or a
  git-ignored `.signing-identity` file (ad-hoc otherwise), so macOS stops re-asking for the mic.
- More diagnostics: start, stop, listener count, model load time, status changes.

Measured end to end (recorder on the virtual mic, M1 Pro at load average 15 to 25): VoxLock at
62 to 67% of real time, 0 dropouts counted by the app over 3 × 18 s; first audio about 0.28 s after
the recording app opens the mic (0.075 s with VoxLock off).
