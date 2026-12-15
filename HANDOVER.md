# Mac Voice Isolator (Promostrat fork): handover

Last audited: v1.3.2 · 2026-12-15 · office testing session (Claude Opus 5.5, MacBook Pro)

## Start here
- **What this is:** Caleb's fork of `ilirhushi/mac-voice-isolator`, a menu bar app plus CoreAudio virtual mic that
  removes other voices (VoxLock, trained on your voice) and noise (DPDFNet) locally. Purpose here: clean input for
  Raycast Dictation in a shared office, so colleagues aren't transcribed during his pauses.
- **State right now (15 Dec):** v1.3.2 installed on the MacBook Pro and in daily dictation use with Raycast. Caleb
  set the Hollyland to gain 5, mono, NC off and retrained (speech now −25 dBFS, was −45; recognises him "fair",
  median 0.67, threshold 0.43). His verdict: "a huge boost"; leaks only when a colleague talks loudly right next to him.
- **Colleague test (15 Dec, results in this session's scratchpad, recordings to be deleted):** at desk distance the
  current voice check already rejects colleagues (1 of 276 windows over threshold; colleagues reach his mic ~10 dB
  quieter). A colleague cohort ("more like you than them") helped only a little, so not built. What still leaks is
  the first ~0.5 s of each burst, passed on level alone.
- **The next step:** ask Caleb (1) whether to build **F18 handling** as 1.4.0: the app intercepts F18 while running
  (event tap; needs Accessibility), passes it straight through to start Raycast dictation, and on stop holds it until
  all audio up to the press has reached Raycast (cap ~2 s), fixing lost dictation tails; when the app isn't running F18
  goes straight to Raycast; confirm Raycast's shortcut is plain F18. (2) whether to make the **first 0.5 s stricter by
  level** (test it offline on the colleague recordings first), and (3) whether to record a colleague talking loudly
  right beside him (the case that actually leaks).
- **Waiting on Caleb:** open the panel once on 1.3.2 and say whether the top/bottom bands are gone (the log's one-off
  "panel dump" line describes the window if not); report the time of any silent dictation.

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
- 2026-12-10 **Hide the virtual mic when the app isn't running** (Caleb: "if the app's not open, nothing can be listening
  to it"). Quitting the app left Voice Isolator Microphone visible, so apps kept reading silence from it. Needs a
  driver change (first one; upstream-compat cost accepted for this) and a driver reinstall. Next priority, next week.
- 2026-12-10 **Busy-Mac step-down** parked in `docs/ideas.md`; build only if a report shows the gate falling behind.
- 2026-12-10 **Cheaper gate approaches instead of always-on separation** (Caleb: "we'll just go with the cheaper
  approaches", after the Neural Engine route proved unworkable). Open to a rebuild or other models on evidence.
- 2026-12-10 **Replay report in the app** (Caleb's design: rolling 2 min of dictation, button at 2:00, raw audio on
  disk under a disguised name, WAV saved with the report, Parakeet word counts and speaker recognition).
- 2026-12-10 **Icon always the plain waveform circle, red only on a problem** (Caleb).
- 2026-12-10 **Voice training per mic; red icon; diagnostics export; review logs after real use** (Caleb). Mic fallback
  is fine on its own; only an untrained mic with "Only my voice" on is a problem.
- 2026-12-10 **Models unload after 1 h unused** (was: kept for the app's life). Caleb chose it.
- 2026-12-10 **Fix dropouts with priority plus a bigger buffer; then build the replay bench** (Caleb's answers).
- 2026-12-10 **Menu bar icon must match other icons' size** (Caleb: "bothers me a great deal").

## Roadmap
### Built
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
1. **Next:** F18 handling (see Start here), then the stricter first 0.5 s, then a labelled test recording ("Check my setup", docs/ideas.md) if the readout and report stay ambiguous.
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
- With the gate's 300 ms look-ahead plus 80 ms chunks and the cushion, audio reaches Raycast ~0.5 s behind his voice;
  stopping Raycast straight after the last word loses that tail (F18 handling would fix it).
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
- For Caleb: build F18 handling (1.4.0)? Raycast shortcut plain F18? Stricter first 0.5 s by level? Record a colleague
  talking loudly beside him? (Suggested: yes, confirm, test offline first, yes.)
- For Caleb: keep the mic open while the app runs (no start clipping, orange mic dot always on)? Default: no, as upstream.
