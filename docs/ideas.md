# Ideas parking lot

Triage at the next milestone. Not in the build queue unless Caleb says "now".

- **"Check my setup" in the app** (Caleb, 10 Dec 2026): analyse a short recording of the room and of
  your speech, then advise on input gain, hardware noise cancelling, macOS mic mode and enrolment
  quality, and say where a problem lies (setup, sample, or model). Builds on the record-once,
  replay-many bench.
- **Idle timeout for the warm models** (Caleb, 10 Dec 2026): drop the loaded models after a long
  unused spell (about 2 h), resetting the timer on each use. Only saves ~165 MB of memory; costs a
  clipped first dictation after each timeout.
- **Gate instead of (or before) separation** (10 Dec 2026, after Caleb asked whether a rewrite or
  other models would help): his problem is colleagues transcribed during his pauses. A level gate
  (collar mic hears him far louder) and/or a speaker-verified gate (speaker embedding every ~0.5 s vs
  his training, silence when it isn't him) are far cheaper than VoxLock's continuous separation.
  Plan: add both as extra configurations in the replay report, compare on his real office audio
  (leaked words, onset/tail, CPU), then refactor the processing core around the winner. Caleb is open
  to a rebuild or different models if the evidence supports it.
- **Step down when the Mac is too busy** (Caleb, 10 Dec 2026): if processing starts falling behind,
  switch the heavy parts off for the rest of that dictation so the transcription stays clean.
  Proposed shape: step down one level, not straight to no filtering (voice filter or speaker gate +
  voice filter → Speaker gate; Speaker gate → Level gate, ~1% CPU). Trigger on sustained slowness
  (e.g. several slow chunks or a dropout within a few seconds), not one spike. Loud, not silent: red
  icon and a panel line for that dictation, a log line, and the session summary records it. Back to
  the chosen mode at the next dictation. Caleb, 10 Dec 2026: build after the replay report, and only
  if it shows the Speaker gate falling behind.
- **Rebrand and UI polish** (Caleb, 15 Dec 2026): a more distinctive name, an app icon carried over
  from the menu bar waveform circle he likes, and a polish of the menu bar panel and Settings, which
  he finds functional but too wordy and dated ("ripped out of Windows 2000"). **Name chosen: Solo**; full title **"Solo - Voice Isolation Utility"** (Caleb, 15 Dec 2026: full title in the About window, Settings header and GitHub description; "Solo" alone in the menu bar, Dock and Finder). **GitHub repo to be renamed `solo-voice-isolation`** and the project folder to `solo-voice-isolation` (Caleb, 15 Dec 2026), after 1.5.0 is installed and before the Solo session, with no session or agent in the folder on either Mac; keep the upstream attribution and the app's internal identifiers (bundle ID, Application Support folder, driver UID) unchanged so permissions and voice training survive
  (Caleb, 15 Dec 2026; check for clashes with existing Mac apps before committing). Clash check 15 Dec: no Mac App Store app named Solo; an open-source GitHub menu bar audio app brumm/Solo shares the name (different bundle ID, no conflict); **Caleb kept Solo** (15 Dec 2026). Plan: its own
  session after 1.5.0 ships; mock-ups approved before building. Virtual mic renamed to **"Solo Microphone (Isolated)"**
  (Caleb, 15 Dec 2026): one driver reinstall with his password, then re-pick it in Raycast.
  **App icon chosen: 1C** (Caleb, 15 Dec 2026, changed from 1A "more balanced"): dark graphite
  rounded-square tile, one luminous teal-green waveform vertically centred and crisp, fainter grey
  waveforms above and below fading towards the edges, subtle vignette. Codex draft in
  `docs/design/solo-icon-1C-draft.png`; to be redrawn as a clean vector for every size.
  **Menu bar icon to match 1C, heavily simplified** (Caleb, 15 Dec 2026): in line with macOS menu
  bar icons, single colour (white/template), keeping the existing colour change to red on a problem
  (e.g. an untrained mic selected); shown to him before use.
  **Panel and Settings look: option 1, native macOS + Solo green** (Caleb, 15 Dec 2026): follows
  light/dark mode; grouped cards with small icons; far less text, explanations behind an "i";
  1C's teal-green as the accent (listening dot, meters, switches). Approved mock-up (left column)
  in `docs/design/panel-style-options.png` (source `.html` beside it); Settings to follow the same style.
  Notes on the mock-up (Caleb, 15 Dec 2026): "Only my voice" gets a targeting-style symbol (e.g. a
  scope / crosshair, SF Symbol `scope`); the background-noise symbol is fine but far too small: make
  the row icons properly sized; replace the word "Settings…" with a bigger cog alone. **Build after
  1.5.0 is installed, in a fresh session** (Caleb, 15 Dec 2026).
  **Render review rulings** (Caleb, 15 Dec 2026): menu bar icon = the wave in a circle; "Only my voice" stays ONE
  row (no switch, no second line): its dropdown has an Off choice and "Retrain my voice…"; on a mic not yet trained
  there is no dropdown, just "Train my voice"; Background noise stays an on/off switch; the rest of the renders OK.
  **Superseded (Caleb, 17 Dec 2026, built in 1.7.1):** "The only time it should say retrain my voice or train my voice
  is if it's not got it, and then the actual training should be in settings." The dropdown now holds only the ways
  and Off; "Train my voice" stays on an untrained mic. He also found it confusing that his main 30-second training
  wasn't an item in Settings: Settings > Voice training now lists "My voice (main training)" first under each mic,
  with its quality, Retrain… and Delete (confirmed in the window; styles kept but unused until retrained).
- **Voice match robustness** **(BUILT in 1.7.0, 17 Dec 2026: TitaNet-small matcher plus six speaking
  styles; plan `docs/superpowers/plans/2026-12-17-voice-match-1.7.0.md`, changes in `docs/fork/CHANGES.md`)**
  (Caleb, 16 Dec 2026, "run the tests"): recognise him when he mumbles,
  chews, drinks or sounds tired. Offline test round first, numbers before building: (1) several
  training styles matched by closest instead of one average; (2) his loudness in his own collar mic
  as evidence it's him; (3) voice match weighed over the whole sentence, not each half-second;
  (4) two or three other speaker models against the current one. Clips recorded with
  `tools/record-voice-tests.command`.
  **Results (17 Dec 2026, offline, shipped gate code reproduced exactly; 6 clips, 2 colleagues held out):** his speech
  let through 69.9% today (normal 98, mumble 30, chewing 50, tired 78, drinking 92, bursts 76); colleague leak 1.3%.
  (1) styles, closest match: 92.7% unseen, leak unchanged. (2) loudness +0.10: 89.3%, safe only if colleagues stay
  well below his level (+0.15 leaks 6.5% with colleagues 6 dB louder): hold. (3) phrase weighing: worse (65%) or
  doubles reply leak (23% to 47%): drop. (4) TitaNet-small: 89.7%, same leak, ~1/4 CPU; others no better.
  TitaNet-small + styles: about 93-99%, leak 1.3-2.1% (5.2% with colleagues 6 dB louder), reply leak 23% to ~30%.
  Switching model means retraining every voice and retuning thresholds. Today's clips were slightly muffled (shirt
  collar: -2 to -3.6 dB above 4 kHz), but style is the larger cost. Solo adds no gain anywhere; full-scale peaks
  come from the mic gain. Scripts/results: session scratchpad `voice-robustness/` (not kept in the repo).
