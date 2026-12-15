# Mac Voice Isolator (Promostrat fork): handover

Last audited: v1.5.0 · 2026-12-15 · office testing session (Claude Opus 5.5, MacBook Pro)

## Start here
- **What this is:** Caleb's fork of `ilirhushi/mac-voice-isolator`, a menu bar app plus CoreAudio virtual mic that
  removes other voices (VoxLock, trained on your voice) and noise (DPDFNet) locally. Purpose here: clean input for
  Raycast Dictation in a shared office, so colleagues aren't transcribed during his pauses.
- **State right now (15 Dec, evening):** v1.5.0 installed on the MacBook Pro and in daily use with Raycast (F18).
  Hollyland gain 5, mono, NC off; his training: speech −25 dBFS, "fair", median 0.67, threshold 0.43.
  - **Other voices to reject:** two colleagues imported from the 15 Dec recordings on his mic (labels are his, stored
    only in the app's local data; never put names in repo files). The nearby colleague is in use (fair, likeness to
    him 0.38); the desk colleague's recording rated poor and is NOT used (desk distance never leaked in tests).
  - **F18 tail-saver:** holds the stop press ~0.63 s until his last words reach Raycast; decided by Raycast's on-screen
    dictation indicator (layer 101, ~120x36 pt) because Raycast reads the mic continuously. Enter is not held (his call).
  - **Gate settings (evidence in this session's experiments):** onset level 9 dB; veto margin −0.05; confirmation lapses
    after 2 vetoed windows; first match 0.30 with colleagues, no hold.
- **The next step (agreed with Caleb):** with no session or agent in the folder on either Mac, rename the GitHub repo to
  `solo-voice-isolation` and the folder to match (`docs/ideas.md` has the steps and what must NOT change: upstream
  attribution, bundle ID, Application Support folder, driver UID), then a fresh session builds the **Solo rebrand**
  from the decisions in `docs/ideas.md` (name, title "Solo - Voice Isolation Utility", mic "Solo Microphone (Isolated)",
  icon 1C, simplified menu bar icon, native panel style with his three notes).
- **Waiting on Caleb:** optional re-record of the desk colleague (talking the whole time) if he wants them used.

## The brief (current)
- Goal: adopt the app as a locally managed fork and validate "Only my voice" for Raycast dictation. Adoption and
  validation, not a redesign (Caleb, 10 Dec 2026).
- Must: own fork as `origin`, upstream kept as fetch-only `upstream`; history, licence and attribution kept; security
  review before privileged install; documented uninstall; loud failure instead of silent unfiltered pass-through.
- Must not: push to upstream; add dependencies or scope without need.
- Baseline config: Hollyland NC off, macOS mic mode Standard, Hollyland gain default, DPDFNet off, VoxLock on, 40 ms,
  0 dB, enrolment on the Hollyland in a quiet room.
- Quality bar: colleagues suppressed in long pauses without clipping the start or end of his words.

### Changes to the brief
- 2026-12-10 (all built by 1.3.0): hide the virtual mic when the app isn't running (driver change accepted); cheaper
  gates instead of always-on separation; replay report (his design); plain icon, red only on a problem; per-mic
  training; models unload after 1 h; menu bar icon sized like others. Busy-Mac step-down parked in `docs/ideas.md`.
- 2026-12-15 (Caleb): mic wakes while the panel/Settings is open; load resilience with fail-open (raw mic, never
  silence); F18 tail-saver (Enter not held); colleague voices to reject; continual learning tested and not built;
  Solo rebrand and repo rename `solo-voice-isolation` (decisions in `docs/ideas.md`, after 1.5.0, fresh session).

## Roadmap
### Built
- Other voices to reject (train or import), onset 9 dB, first-match and confirmation-lapse rules, gate-level
  tests (v1.5.0)
- F18 tail-saver: holds the stop until his words are delivered, Raycast indicator detection, panel caption (v1.4.0–1.4.2)
- Load resilience: output cushion one chunk + 120 ms (ends the steady output dropouts), real-time processing and
  feeder threads, raw mic stands in when processing is late (logged), bounded catch-up; reliable mic wake when Raycast
  starts (virtual mic running flag + 0.5 s backstop); panel fits content; blue bypass line when off (v1.3.2)
- Mic opens while the panel or Settings shows; preview audio never kept for the replay report (v1.3.1)
- Mic hidden while app closed (driver heartbeat), clip meter, 30 s training + quality score + personal threshold,
  live readout, report separability warning, report keeps mid-run dictation (v1.3.0)
- Replay report, voice gates (level, speaker, speaker + voice filter), Speaker gate default, phantom-listener fix,
  plain icon (v1.2.0)
- Per-mic voice training, red alert icon, diagnostics file plus Markdown export in Settings, session summaries (v1.1.2)
- Fork set-up, baseline tag `baseline-upstream-v1.1.0`, security review (`docs/fork/SECURITY-REVIEW.md`) (v1.1.1)
- App fixes, listed in `docs/fork/CHANGES.md`: warm models with 1 h idle drop, 4 VoxLock threads, +40 ms cushion,
  loud warnings, idle-CPU fix (31% to 0.1%), menu bar icon size, local diagnostics log, Developer ID signing option (v1.1.1)
### In progress
- nothing
### Blocked
- Real-voice validation — needs Caleb's enrolment and office use — since 2026-12-10
### Still to build
1. **Next:** the repo/folder rename, then the Solo rebrand in a fresh session (docs/ideas.md) ("Check my setup", docs/ideas.md) if the readout and report stay ambiguous.
2. Reconsider the default mode: the Speaker gate is unproven on his real voice (first report: voice match unreliable).
3. At the log review: remove the worker-thread raise for the voice-filter path (the gates now run single-threaded on a
   real-time thread, so it only matters there).
4. Refactor the processing core around the mode his replay report picks (see docs/ideas.md).
5. Mac mini install (same steps; needs its own password step).
### Later / ideas parked
- See `docs/ideas.md` ("Check my setup" in the app, level gate).

## Decisions that shape the code
- 2026-12-10 Keep the project's own driver, not Loopback: the driver reports how many apps listen, which drives the
  "mic only open when used" feature; Loopback can't. Loopback stays useful for monitoring only.
- 2026-12-10 Driver untouched (bundle ID and UID as upstream) so upstream merges stay easy.
- 2026-12-10 CoreML provider tried: not compiled into sherpa-onnx's static runtime, silently falls back to CPU.

## Project map
| Path | What's there |
|---|---|
| `App/Sources/VoiceIsolator/` | Swift app: `AppController` (state, warnings), `Processor` (model thread, `ModelCache`), `AudioPipeline`, UI |
| `App/Sources/CAudioIO/` | C realtime rings, AUHAL callbacks, worker-thread priority helper |
| `Driver/` | HAL virtual mic (libASPL); heartbeat: device exists only while the app pings it |
| `scripts/` | `build.sh`, `install.sh`, `uninstall.sh`, `fetch-deps.sh` |
| `docs/fork/` | security review, fork change log |
| `VERSION` | fork version, stamped into the app by `build.sh` |

## Environment and what a fresh clone is missing
| Name | What it's for | Where it's set | Required? | Status |
|---|---|---|---|---|
| `CODESIGN_IDENTITY` | certificate SHA-1 to sign the app (keeps mic permission across rebuilds) | env, or git-ignored `.signing-identity` | optional (ad-hoc otherwise) | set on MacBook Pro (Developer ID) |

Git-ignored and recreated by `scripts/fetch-deps.sh`: `Vendor/`, `App/Vendor/`, `.downloads/`. Build output: `build/`.

## Known issues and gotchas
- 1.3.2's panel-bands fix is unverified on screen; builders must never open on-screen windows or menu bar items to
  check UI (a test harness put a test-tube icon in Caleb's menu bar on 15 Dec). Off-screen renders only; look at the
  real panel only via Caleb or a screenshot he takes.
- The driver's listener count can stick at 1 after a dictation; macOS's per-app notifications also failed once. The app
  relies on macOS's list of reading apps, triggered by the virtual mic's running flag and a 0.5 s backstop (1.3.2).
- Under sustained overload (67–100% of a core) the kernel can demote the real-time processing thread; the log says
  "DEMOTED" and the raw mic covers audio meanwhile.
- Audio reaches Raycast ~0.5 s behind his voice; the F18 tail-saver covers stops by F18, not by Enter.
- A colleague replying straight after him gets ~1 s through in every version (1 s match window, 300 ms look-ahead,
  400 ms hold); shortening those would cost first words. Chewing while dictating makes the voice match doubt him.
- The driver's listener count is unreliable both ways; the app uses macOS's reader list plus the running flag.
- Five lines in the live diagnostics log at 15 Dec 11:00:21–11:00:30 came from a builder's bench, not the app.
- Neural Engine/CoreML route tested 10 Dec: VoxLock runs ~6x slower and outputs NaN; not viable without re-exporting
  the model (days, high risk).
- Driver and app must be installed together: the new driver shows no mic until the app pings it.
- Gates delay audio 0.3 s: if an app stops reading right after the last word, that last 0.3 s is lost.
- Speaker gate: the first 0.5 s of fresh speech is let through on level alone, so a colleague as loud as Caleb leaks
  ~0.17 s at each start. Real office numbers still unknown.
- A full replay report on one thread takes minutes (16 min on a heavily loaded Mac with the old config set).
- VoxLock is CPU heavy: ~62% of real time at 40 ms on an M1 Pro (4 threads). On a very busy Mac it can still fall
  behind; the app then shows "Processing can't keep up".
- Diagnostics buttons in Settings compile and the log file is verified; the buttons themselves weren't clicked in testing.
- Mic opens only when an app uses the virtual mic, so the first ~0.3 s after Raycast starts listening isn't captured.
- Suppression depends on voice similarity: a synthetic voice like "me" leaked through in the offline test.
- zsh shadows `log`: use `/usr/bin/log show --predicate 'subsystem == "agency.prompt-digital.VoiceIsolator"'`.
- If Voice Isolator Microphone becomes the system default input, pick the Hollyland explicitly in the app.

## Recent sessions
- 2026-12-15 (afternoon, 1.4.0 → 1.5.0): F18 tail-saver (three live iterations to find a reliable dictation signal);
  colleague cohort with four offline experiments on his real audio (onset, continual learning: not worth it, first
  match, overlap, turn-taking); two adversarial reviews with fix rounds; installed with both colleagues imported.
- 2026-12-15 (office, v1.3.1 → 1.3.2): gain and retraining; colleague cohort test (not worth building); mic wakes with
  the panel (1.3.1); load resilience with two adversarial reviews (1 Critical fixed); silent-dictation bug found by a
  reader log and fixed in two steps; 1.3.2 installed and checked live (wake in 0.15 s, 0 dropouts).
- 2026-12-10 (late, v1.3.0): two builders + adversarial review (no Critical; fix round done); installed and tested live.
- 2026-12-10 (evening): first real replay report (747 s on a very busy Mac); voice match unreliable on office audio;
  Caleb asked for the virtual mic to disappear when the app isn't running. Paused until next week.
- 2026-12-10 (v1.2.0): replay report (two builders), Neural Engine research (no), voice gates (builder), Speaker
  gate default, phantom listener found and worked around, Raycast is not the culprit (it reads the Hollyland).
- 2026-12-10 (v1.1.2): per-mic training, red icon, diagnostics export; tested migration, filter on, red state on an
  untrained mic. Left: Caleb's real use, then the log review.
- 2026-12-10 (v1.1.1): forked, reviewed, built, installed driver and app on the MacBook Pro; reliability fixes; offline
  and end-to-end tests with synthetic voices. Left: Caleb's enrolment and Raycast test, replay bench, Mac mini.

## Open questions
- For Caleb: re-record the desk colleague? Repo rename to `solo-voice-isolation` (agreed; do it when nothing runs).
- For Caleb: keep the mic open while the app runs (no start clipping, orange dot always on)? Default: no.
