# Solo 1.7.0: TitaNet-small voice matcher and speaking styles (implementation plan)

Approved by Caleb 17 Dec 2026 ("yes lets build both"). Evidence: `docs/ideas.md` "Voice match robustness" (17 Dec results) and the session scratchpad harness `voice-robustness/` (swift/main.swift, swift/VoiceGateX.swift, out/*.txt). His audio in the harness's `data/` folder never goes into the repo or the tests; tests use synthetic `say` voices and synthetic vectors only.

## 0. Facts this plan rests on (checked in code)

- **The shipped matcher** is WeSpeaker ResNet34, fetched by `scripts/fetch-deps.sh` (`GATE_URL/speaker-recongition-models/wespeaker_en_voxceleb_resnet34.onnx`, SHA `6928c40c…f8`) into `App/Vendor/models/speaker.onnx`. `scripts/build.sh` copies the whole `App/Vendor/models/` folder into `Solo.app/Contents/Resources/Models/` and refuses to build without `speaker.onnx`.
  - `scripts/fetch-replay-models.sh` puts a second copy named `speaker.onnx` in `~/Library/Application Support/VoiceIsolator/ReplayModels`.
  - `ReplayModels.preferBundled("speaker.onnx")` (in `SherpaModels.swift`) falls back to that copy.
- **How profiles are stored:** `VoiceProfileStore` keeps them in `Diag.directory` as `voice-profile-<sampleKey>.json` and `other-voice-profile-<sampleKey>.json`.
  - A cached profile is used only if `version == 2` and `sampleKey` matches.
  - It records no model. Bumping the version in place would make 1.6.3 and 1.7.0 keep overwriting each other's files on every rollback.
- **The 1.6.3 clean-up sweep:** `OtherVoiceStore.sweepUnlisted()` (1.6.3) deletes any top-level file starting with `other-voice-48k-` or `other-voice-profile-` that its list doesn't name. New files must never use those prefixes at the top level.
- **Re-embedding is already automatic:** `checkVoiceTrainings()` and `checkOtherVoices()` call `VoiceProfileStore.ensure` (a one-thread background queue) for any training with no known profile. Pointing the store at a new per-model folder plus the new model file is enough to re-embed his sample and both colleagues on first launch.
- **Gate timing:** `VoiceGate` has `lookAheadMs 300`, `holdMs 400`, `embedEveryMs 250`, `embedWindowMs 1000` and `firstEmbedMs 500`. The embedding runs synchronously in `process()` on the processing thread.
  - The output delay is the look-ahead alone. The model only changes how long a chunk that contains an embedding takes to process.
  - Harness, one thread: ResNet about 98 to 121 ms per 1 s embedding, TitaNet-small about 27.6 ms (`out/models0.txt`, `models5.txt`).
- **The harness tested TitaNet "at 0.35" as a shift.** It added `0.433 − 0.35 = 0.083` to the owner score and to every colleague score (`main.swift` `runGate`). As a result:
  - the veto margin of −0.05 and the 2-window lapse were tested unchanged;
  - the first-match bar of 0.30 was effectively **0.217 in raw TitaNet scores**.
- **TitaNet numbers from the harness:**
  - his training: median 0.612, low tenth 0.469, so the rule gives a threshold of 0.369;
  - profile likeness to him: colleague A 0.322, colleague B 0.183; both colleagues usable;
  - colleagues' 1 s windows: median 0.176, p95 0.311, p99 0.341, maximum 0.355; the veto catches 222 of 223;
  - his speech let through, single profile: 89.7% at 0.35, 88.0% at 0.37, 83.0% at 0.40;
  - colleague leak 1.30% at every threshold from 0.20 to 0.45 (the leak is on level, at phrase starts);
  - with styles from the first halves of his clips at 0.35: 98.9% of his speech passes and colleagues leak 2.06% (5.20% with colleagues 6 dB louder); replies leak 29.5%.
- **The session-ended log line** is built in `AppController.stopAudio`. It already includes the mic name; colleague labels are never logged.

## 1. Measurements before any builder starts (the controller, in the scratchpad harness)

Builders can't do these; the harness holds Caleb's audio. If the scratchpad has been cleared, rebuild it from `docs/ideas.md` and the Desktop clips (still outside the repo). Each result becomes a ruling in the ledger (section 7).

| # | Measure | Why | Decides |
|---|---|---|---|
| M1 | TitaNet with **full-clip** styles: all 6, 4 (no drinking or bursts), 5 (no bursts). Run at the rule threshold, with colleagues at 0 and +6 dB, and with colleagues trained and untrained | Only half-clip styles were tested with TitaNet. With ResNet, full-clip styles raised colleague A's leak (`ideas.txt`: 4.53%, "A 1.1/11.3") | Which styles are on by default (Q4) |
| M2 | Colleagues' **first-window (0.5 s)** scores against the max over his profiles, TitaNet | The first-match bar of 0.22 is only as safe as the veto. ResNet's colleague first scores were 0.12 to 0.27 | Keep 0.22, or move it |
| M3 | Likeness of each style profile to his main profile, of each colleague to each style, and the three style guards (section 3.2) on his real profiles | No numbers yet for `styleMinLikeness` or the guard shares | `styleMinLikeness`, and whether any real style would be refused |
| M4 | Rule threshold 0.369 against a flat 0.35, both with styles | The test ran at 0.35, but the rule gives 0.37 for his training | The threshold margin (0.10 or 0.12) |
| M5 | Synthetic bench with TitaNet: Fred against Fred3 likeness (the "it's really him" guard) and the existing `voice_gate_test` sanity numbers | `tooLikeOwner 0.75` was tuned on ResNet | `tooLikeOwner`, and the test's sanity limits |
| M6 | TitaNet model load time and memory (`makeBoosted` log line), and first-launch re-check time for 1 owner + 2 colleagues + 6 styles | Load and stall effects | The notes in CHANGES and HANDOVER |

## 2. Model delivery and fail-safe (chunk 1)

- **Fetch** (`scripts/fetch-deps.sh`): add `TITANET_SHA` and `fetch "$GATE_URL/speaker-recongition-models/nemo_en_titanet_small.onnx" App/Vendor/models/speaker-titanet-small.onnx "$TITANET_SHA"`. Keep upstream's "recongition" spelling in the URL.
  - The candidate pin is `ad4a1802485d8b34c722d2a9d04249662f2ece5d28a7a039063ca22f515a789e`, the hash of the copy the harness used.
  - The builder must download a fresh copy and confirm it matches before pinning. If it differs, stop and report; don't pin a new hash without a ruling.
  - Stop fetching `speaker.onnx`.
- **A new file name on purpose:** no copy of the ResNet `speaker.onnx` (old Vendor copies, the ReplayModels download, a 1.6.3 bundle) can ever be loaded as the new model.
- **Build** (`scripts/build.sh`): the required model list becomes `silero_vad.onnx speaker-titanet-small.onnx`. Delete any `speaker.onnx` from the bundle after the copy, because old dev checkouts still have it in `App/Vendor/models`.
- **Replay models** (`scripts/fetch-replay-models.sh`): drop the speaker model. The report uses the bundled matcher only.
  - `ReplayModels.speaker` resolves only to the bundled `speaker-titanet-small.onnx`, with no download-folder fallback. Missing means `hasSpeaker == false`, which the report already lists as missing.
- **Licence:** NVIDIA's model page for titanet_small says "License to use this model is covered by the license of the NeMo Toolkit". The NeMo Toolkit is Apache-2.0.
  - The builder confirms NeMo's `LICENSE` is Apache-2.0 and whether the repo has a NOTICE file to reproduce.
  - Add a `THIRD_PARTY_NOTICES.md` row: "NVIDIA NeMo TitaNet-small (`speaker-titanet-small.onnx`, sherpa-onnx release copy) | speaker matching for the speaker gate and the replay report | Apache-2.0, NVIDIA".
  - Mark the WeSpeaker row "used until 1.6.3, no longer bundled".
- **Fail-safe** (keeps today's loud behaviour; nothing new passes silently):
  - The model missing or failing to load already gives `ModelFiles.speaker == nil` or `loadSpeaker` returning nil. The gate modes then set "The speech models could not be loaded, so other voices are NOT being removed. Reinstall the app." with a red icon and a log line, and profiles fail with `.modelsMissing`.
  - Keep exactly that. `ModelFiles.inBundle()` looks only for `speaker-titanet-small.onnx`; an old `speaker.onnx` beside it is ignored. Refactor it to `inBundle(base:)` so this can be tested.
  - **New guard:** `SpeakerEmbedder.dim` (from `SherpaOnnxSpeakerEmbeddingExtractorDim`).
    - `VoiceGate.init` returns nil when `reference.voice.embedding.count != embedder.dim`. That gives the existing loud "The voice gate could not start…".
    - Style or colleague vectors of the wrong size are dropped and logged.
    - Today a mismatch would make `cosine` return 0. Every window would then be "not him", muting his words without saying so (fail-closed and silent).
  - Launch log line: `voice matcher: TitaNet-small (speaker-titanet-small.onnx, 192-dim)`, or `voice matcher FAILED to load`.

## 3. Voice match rules (chunk 1)

### 3.1 Model-specific constants: new pure file `App/Sources/VoiceIsolator/SpeakerModel.swift`

`struct SpeakerModelSpec { id, fileName, profileFolder, thresholdMargin, thresholdFloor, thresholdCeiling, firstMatchBarWithOthers, styleMinLikeness }`, with `static let current = .titanetSmall`. `.resnet34` is kept as data only, for documentation and tests.

| Value | ResNet (1.6.3) | TitaNet-small (1.7.0) | Source and status |
|---|---|---|---|
| threshold rule | low − 0.10, 0.35 to 0.45 | **low − 0.10, floor 0.35, ceiling 0.40** | Floor = the colleague 1 s maximum, 0.355 (untrained colleagues still kept out). Ceiling: at 0.40 he loses 17%, so a consistent training never makes it stricter. His training: **0.369**. M4 may set the margin to 0.12, landing on the tested 0.35 |
| first-match bar with colleagues | 0.30 | **0.22** | = the tested shifted 0.217. Needs M2 |
| veto margin | −0.05 | **−0.05** | Model-independent as tested (the shift applied to both sides) |
| confirmation lapse | 2 windows | **2** | Same |
| onset | 9 dB | **9 dB** | Level only |
| `tooLikeOwner` / `maxOwnerVetoShare` | 0.75 / 2% | **0.75 / 2%** pending M5 | Synthetic bench |
| quality bands (good ≥0.65/0.55, poor <0.50/0.40) | as is | **as is** (his training stays "fair": 0.612/0.469) | Q7 |
| `styleMinLikeness` | — | **0.45 placeholder** | M3; must be ≥ the strongest colleague likeness (0.322) + 0.10 |

`VoiceProfile.personalThreshold`, `GateRules.matchThreshold` and the replay report's notes read these from `SpeakerModelSpec.current`. `GateRules` stays pure: it takes the bar as a parameter whose default comes from the spec, so the test bench still compiles it alone.

### 3.2 Matching over several styles, the veto, and the guards

- **His score per window:** `S = max(cos(e, main), cos(e, style₁…ₙ))` over the usable profiles, plus which one won (`GateRules.ownerScore(_:) -> (value, index)`, pure).
  - `VoiceGate` fills preallocated slots, as it already does for colleagues' similarities: no allocation on the real-time thread.
  - `GateRules.step` is unchanged and takes `S` as `ownerSimilarity`.
- **One threshold for every style:** `T` = the main training's rule threshold. This is what was tested.
  - Per-style thresholds are not used to decide. Weak styles such as mumbling would sit on the 0.35 floor anyway, and strong ones would only be stricter than tested.
  - Each style's own quality (median and low tenth from leave-one-out) is shown in Settings and logged. It is information only.
- **The veto works on `S`.** `isHim` needs `S ≥ T` and `S − max(colleague) ≥ −0.05`. A colleague window that scores 0.36 on a style but 0.6 on its own profile is vetoed. The style's credit is what the veto removes, so a colleague can never win on a style's credit.
- **Colleagues are vetted exactly as in 1.6.3:** `GateRules.use(of:owner:)` checks against his main training's windows only. Adding styles therefore never changes which colleagues are used (regression test). Styles can only raise his window scores, never lower them.
- **Style guards** (new `GateRules.styleUse(style:main:usableColleagues:threshold:)`, pure). A style is **refused** (not given to the gate) if any of these holds:
  - **(a) Not him:** `likeness(style, main) < styleMinLikeness`, for example a colleague talking during the recording.
  - **(b) It gives a colleague credit:** more than 2% of a colleague's 1 s check windows (stored in its profile since version 2) would pass on this style and not be vetoed. That means `cos(w, style) ≥ T` and `cos(w, style) − colleague's own leave-one-out similarity ≥ −0.05`.
  - **(c) A colleague can't mute him, checked per style:** more than 2% of the style's own windows have `leave-one-out similarity − cos(w, colleague) < −0.05`.
  - When a colleague clashes with a style, the **style** is dropped and the colleague kept (Q4b). The colleague's protection matters more, and a style that clashes would have been vetoed in that very case anyway.
- **What reaches the gate:** `VoiceGate.Reference` gains `styles: [OwnerStyleRef]` (`id` = the style's kind, never a name). `setStyles(_:)` swaps them in place, like `setOthers`, so a style finishing its check mid-session doesn't rebuild the gate.
  - With no styles and no colleagues, the gate output must still be **byte-identical** to the 1.4.2 gate (existing test).

## 4. Profiles by model, migration and rollback (chunk 1 for the store, chunk 2 for styles)

- **A folder per model:** `VoiceProfileStore.directory = Diag.directory/profiles-titanet-small/`, created owner-only (0700). It holds `voice-profile-<key>.json`, `other-voice-profile-<key>.json` and `voice-style-profile-<key>.json`.
  - `VoiceProfile` gains `model: String`. `currentVersion` becomes 3.
  - `cached()` needs version 3, `model == SpeakerModelSpec.current.id` and a matching key.
- **Nothing old is touched:** 1.7.0 never reads, writes or deletes the top-level 1.6.3 profile files.
  - `forget()` removes only the new folder's file.
  - `OtherVoiceStore.delete` removes the recording, the new-folder profile and the old top-level profile, as today. The recording is gone, so the old profile is an orphan.
  - `sweepUnlisted` also sweeps `profiles-titanet-small/other-voice-profile-*`.
- **First launch:** the existing checks find no profile in the new folder and rebuild in the background.
  - Order: his main training first (the gate waits only for it), then colleagues, then styles.
  - Meanwhile the existing loud line shows: "Checking your voice training on this mic (a few seconds). Other voices are NOT being removed until it's done." Raw audio passes, as today.
  - Log: `voice training check on <mic> (… ms): … (TitaNet-small; the 1.6.x profile is kept for rollback)`.
- **Style recordings** (chunk 2): `voice-style-48k-<micKey>-<kind>.f32` plus the list `voice-styles.json`, owner-only, at the top level. The names never start with `other-voice-`, so the 1.6.3 sweep can't remove them.
- **Rollback to 1.6.3:** install the 1.6.3 release.
  - It reads `voice-sample-48k-*.f32`, its version 2 top-level profiles, `other-voices.json` and the recordings. It ignores `profiles-titanet-small/` and `voice-style-*`.
  - If he retrained in 1.7.0, 1.6.3 rebuilds a ResNet profile from the new sample, as it always does.
  - Returning to 1.7.0 finds its own folder intact. There is no back-and-forth overwriting.
- **Unchanged:** bundle ID `agency.prompt-digital.VoiceIsolator`, the Application Support folder, the driver UID, the executable `VoiceIsolator`, the log subsystem, and the UserDefaults key `voiceSamples`. Styles get their own file, not a UserDefaults key.

## 5. Latency, load and logging

- **Latency:** unchanged by construction. No timing constant moves (look-ahead 300, hold 400, window 1000 every 250, first match at 500). The output stays look-ahead-delayed.
  - Each embedding costs about a quarter of the CPU, so chunks containing one overrun less often. Expect fewer slow chunks and fewer raw-mic stand-ins.
  - Styles add up to 6 dot products of 192 numbers per window, a few microseconds; logged alongside the existing colleague comparison time.
- **Load:** the model file is 40 MB against 26.5 MB, so loading is likely slightly slower. M6 measures it, and the existing `voice matcher model loaded in N ms` line records it live.
  - The first-launch re-check takes CPU in the background on one utility thread.
  - Installs go through the existing Raycast guard; `install.sh --app-only` is enough because the driver is unchanged.
- **Session-ended line** (chunk 2 formats it; chunk 1 adds the counters to `Processor.Stats`):
  - The gate keeps a fixed 100-bin histogram of `S` (0.00 to 0.99) and a count of wins per profile slot (main + 6) over windows that counted as him. Arrays are fixed-size: nothing is allocated on the real-time thread.
  - Appended only when the speaker gate ran: `, voice match median 0.48 over 212 windows (186 as you), matched as: training 64%, mumbling 21%, tired 15%`.
  - Style kinds only. No colleague labels, no audio, nothing else new beyond the mic name the line already has.
  - The formatter is a pure function, so it can be tested.

## 6. Interface: every visible change is a question for Caleb (recommended default in bold)

1. **Q1, the panel row:** "Only my voice" stays one row with the dropdown (ways, Off, "Retrain my voice…"). **Default: no change to the row or its dropdown.** Alternative: add "Add a speaking style…" under Retrain.
2. **Q2, the training window** (opened by "Retrain my voice…"): a "What to record" menu at the top. **Default: "My voice" (today's script, unchanged), then Dictating, Mumbling, Chewing, Tired, Drinking, Dictation bursts.** Each style shows one instruction line (for example "Dictate as usual while chewing") and a tick if already recorded. 30 s each, same level meter. Recording a style again replaces it.
3. **Q3, Settings > Voice training:** under each mic, **a "Speaking styles" line ("4 of 6 recorded") with each style's state: used, checking, or "Not used: too close to Colleague 2" / "doesn't sound like your training", plus a delete for each.** Colleague labels appear only here, never in the log.
4. **Q4, which styles count:** **default all six, each used only if it passes the guards. Drinking and bursts drop from the default if M1 shows them pushing the leak above 2.1%.** Q4b: on a clash, drop the style and keep the colleague (default).
5. **Q5, bringing in the six Desktop clips:** **default: a one-off `scripts/import-voice-styles.sh "<folder>" --mic-name "<mic>"`.**
   - It maps the clips by name ("1 normal" → Dictating, "2 mumble" → Mumbling, … "6 dictation bursts" → Bursts).
   - It refuses while Raycast's indicator shows (`raycast-guard.sh`) and while Solo runs (the existing app lock). Caleb quits Solo when not dictating, runs it, and it relaunches Solo.
   - It needs a new CLI flag, `--import-voice-style <wav> --style <kind>`, beside `--import-other-voice`, with the same level check, profile check and 60 s cap. The clips are 30 s (bursts 40 s), 48 kHz mono 24-bit, which `AVAudioFile` reads as float.
   - Alternative: "Add from file…" in Settings.
   - Also confirm: were the clips recorded on the same mic as his training (the raw wireless receiver)? Styles are per mic.
6. **Q6, first-launch wording:** **default: reuse the existing "Checking your voice training…" warning.** Alternative: a one-off "Updating your voice training for the new voice matcher".
7. **Q7, quality labels:** TitaNet scores run about 0.05 lower than ResNet's. **Default: keep the good/fair/poor bands; his training stays "fair".**
8. **Q8, the live readout:** **default unchanged ("Voice match 0.52 · you · gate open").** Alternative: name the style that won ("you (mumbling)").

Builders render the training window (each state) and the Settings section off-screen only, via `--render-ui` (new scenes in `UIRender.swift`, `Tests/solo_render_test.sh`). Nothing goes on screen. The visual-render-gate applies before merge.

## 6b. Caleb's answers (17 Dec 2026)
Q1 keep the panel row as is; Q2 "What to record" menu in the training window; Q5 Claude imports the six Desktop clips
during the install (CLI flag + script); Q3 a styles list in Settings. Q4 all six (R7), Q6–Q8 defaults (not asked:
no visible change beyond the existing wording, bands kept, live readout unchanged).

## 7. Rulings ledger (seeded)

- R1: The new model's file name is `speaker-titanet-small.onnx`; no fallback to `speaker.onnx` anywhere.
- R2: One threshold for every style (the main training's rule); per-style thresholds are information only.
- R3: The first-match bar for TitaNet is 0.22 (tested 0.217), pending M2.
- R4: Profiles live in a per-model folder; 1.7.0 never touches the top-level 1.6.3 profiles except deleting a removed colleague's old profile (as today).
- R5: On a style-versus-colleague clash, drop the style.
- R6: A mismatched profile size means a loud gate failure, never a silent "not him".
- R7 (M1): all six styles on by default; guards refused none; trained-colleague leak 2.06% at 0 dB.
- R8 (M2): first-match bar 0.22 kept (0 trained-colleague first windows passed at 0.20–0.30).
- R9 (M3): styleMinLikeness 0.45 (strongest colleague 0.322; weakest real style 0.594).
- R10 (M4): margin 0.10 (threshold 0.369); flat 0.35 doubles untrained leak.
- R11 (M5): tooLikeOwner 0.75 kept; voice_gate_test passes on TitaNet, no limits rebased.
- R12 (M6): TitaNet load 84–108 ms, +~100 MB RSS; 1 owner + 2 colleagues + 6 styles re-check ~11 s on one thread.
- R13 (follow-up sweep): styles let untrained voices through 4.6–12.9% (11–17% at +6 dB). A style counts only at
  >= styleBar 0.42 (main still uses T): untrained leak back to 1.47% / <=3.7% (+6 dB), trained 1.30 / 2.05%; his pass
  95.6–96.2% (vs 83–88% no styles, 98–99% with no bar). Per-style rule bars failed (+6 dB 6.9–16.7%). Cost if wrong:
  ~2–3 points of his gain; reversible by one constant.
- Hash ad4a1802…789e confirmed on a fresh download; NeMo licence Apache-2.0, no NOTICE file.

## 8. Chunks

Run them in sequence: chunk 2 builds on chunk 1's interfaces. Chunk 2's builder may start the store, CLI and interface work against the interface list below while chunk 1 is in review. The two chunks touch different files. Both are **Tier A** and get the adversarial Opus review:
- chunk 1 is the live audio path, the safety guards and the model;
- chunk 2 decides which styles reach the live gate, migrates on-disk data and runs the import.

Commit with pathspecs only. Builders don't push, never install, and never open windows or menu bar items.

### Chunk 1: model, rules, gate, per-model profiles (Tier A). About 13 files, about 750 changed lines (about 350 of them tests)

Files:
- `scripts/fetch-deps.sh`, `scripts/build.sh`, `scripts/fetch-replay-models.sh`, `THIRD_PARTY_NOTICES.md`
- `App/Sources/VoiceIsolator/SpeakerModel.swift` (new), `SherpaModels.swift` (`ReplayModels.speaker`, `SpeakerEmbedder.dim`), `VoiceProfile.swift` (model tag, version 3, folder, spec thresholds, `Kind.style`), `GateRules.swift` (`ownerScore`, bar parameter, `styleUse`), `VoiceGate.swift` (`Reference.styles`, `setStyles`, size check, histogram and win counts), `Processor.swift` (`ModelFiles.inBundle(base:)`, `update(ownerStyles:)` versioned like colleagues, `setStyles` in place, new `Stats` fields), `OtherVoices.swift` (profile paths in both places, sweeps the subfolder)
- `Tests/other_voices_test.swift`, `Tests/voice_gate_test.swift`, `Tests/voice_gate_test.sh`, `Tests/speaker_model_test.swift` (new, pure, temporary folder)

Interface for chunk 2: `VoiceProfileStore.Kind.style`; `Processor.update(ownerStyles: [OwnerStyleRef])`; `GateRules.styleUse(...) -> StyleUse` (`.usable`, `.notYou(Float)`, `.givesCredit(id, share)`, `.mutedBy(id, share)`, `.wrongSize`); `Processor.Stats.matchHistogram`, `.styleWins`; `SpeakerModelSpec.current`.

`update(otherVoices:)` and the `AppController` call sites stay unchanged, so chunk 1 compiles on its own.

Tests that must fail on 1.6.3 code:
- `ownerScore` with main 0.30 and a style 0.40 at T = 0.369 counts as him. A colleague at 0.50 vetoes that window, and "closer to" names the colleague.
- First match at 0.25 with colleagues is provisional-him at bar 0.22; at 0.20 it isn't.
- Threshold rule: TitaNet low 0.469 gives 0.369; 0.30 gives 0.35; 0.60 gives 0.40.
- Each style guard refuses on synthetic vectors (a), (b) and (c), and passes a clean style.
- Colleague usability is identical with and without styles over a sweep.
- `speaker_model_test`:
  - a version 2 or other-model profile in the folder isn't used;
  - a top-level legacy `voice-profile-<key>.json` survives `loadOrBuild`, `save` and `forget` byte for byte;
  - `ModelFiles.inBundle(base:)` with only `speaker.onnx` present gives `speaker == nil`;
  - `ReplayModels.speaker` never resolves to the download folder.
- `voice_gate_test` (real TitaNet, synthetic voices):
  - a 256-dim profile makes `VoiceGate` nil;
  - with no styles or colleagues, the output is byte-identical to the 1.4.2 gate;
  - a synthetic "mumbled Fred" style (Fred low-passed and 8 dB down) raises Fred-mumbled's pass share, while Ralph's leak with the style is at most without it plus 0.5 points;
  - `setStyles` in place equals a rebuilt gate.
  - Existing checks are re-run on TitaNet. Sanity limits (for example `colAlone.open > 0.3`) may be re-based only from M5's printed numbers. Safety checks are never loosened.

### Chunk 2: styles store, interface, import, logging, report, docs (Tier A). About 15 files, about 900 changed lines

Files:
- `App/Sources/VoiceIsolator/VoiceStyles.swift` (new, pure): `VoiceStyleKind`, `VoiceStyleStore` (owner-only, list lock, unreadable list refuses changes), the summary formatter.
- `AppController.swift`: style checks queued after owner and colleagues, `usableOwnerStyleRefs()` via `GateRules.styleUse`, push on every change to the owner profile, colleagues or styles, the session-ended line.
- `OtherVoiceImport.swift` (`--import-voice-style`), `scripts/import-voice-styles.sh` (new).
- `VoiceIsolatorApp.swift` (training window "What to record", Settings styles list), `SoloModel.swift`, `SoloText.swift` (style names and prompts), `UIRender.swift` (scenes).
- `ReplayEngine.swift`: says "TitaNet" in its notes; the speaker-gate setting includes styles, and segment labelling uses the max over styles.
- `VERSION` → 1.7.0, `docs/fork/CHANGES.md`, `README.md` (status line), `docs/ideas.md` (entry marked built), `HANDOVER.md`.
- `Tests/voice_styles_test.swift` (new), `Tests/solo_text_test.swift`, `Tests/solo_render_test.sh`.

Tests that must fail on 1.6.3 code:
- store round trip; owner-only permissions; one recording per kind per mic, replaced; delete removes recording and new-folder profile.
- **Rollback probe:** build 1.6.3's `OtherVoices.swift` from git (`git show 55e83c9:…`, renamed, like the `VoiceGate142` trick), run its `sweepUnlisted` on a folder with every 1.7.0 file, and check nothing is removed.
- CLI argument parsing for `--import-voice-style` (missing `--style`, unknown kind, both mic flags).
- Import run with `--data-dir` on synthetic `say` audio: a style is saved and its profile is in the model folder.
- Session summary: median from the histogram, shares, empty when no speaker gate ran, and no label text in it.
- Style text helpers; render scenes exist and render.

Not covered by tests (Caleb's own check after install): first launch on his real data. The log shows owner, both colleagues and the imported styles re-checked with TitaNet, the 1.6.3 files untouched (compare `ls -l` before and after), and dictation summaries with a match median.

## 9. Order of work

1. M1 to M6 → rulings R3 and R7–R12 → Caleb answers Q1–Q8 (defaults stand if he says "defaults").
2. Chunk 1 (builder) → adversarial review → one fix round → merge.
3. Chunk 2 (builder) → render gate plus adversarial review → one fix round → merge.
4. Full suite, plus a release rehearsal on a lab copy of the Application Support folder, including a 1.6.3 rollback rehearsal on that copy.
5. Install with `--app-only` under the Raycast guard.
6. Caleb runs the style import, then the handover.

### Critical Files for Implementation
- /Volumes/Promostrat/Files/solo-voice-isolation/App/Sources/VoiceIsolator/GateRules.swift
- /Volumes/Promostrat/Files/solo-voice-isolation/App/Sources/VoiceIsolator/VoiceGate.swift
- /Volumes/Promostrat/Files/solo-voice-isolation/App/Sources/VoiceIsolator/VoiceProfile.swift
- /Volumes/Promostrat/Files/solo-voice-isolation/App/Sources/VoiceIsolator/Processor.swift
- /Volumes/Promostrat/Files/solo-voice-isolation/App/Sources/VoiceIsolator/AppController.swift
