# Solo - Voice Isolation Utility (Promostrat fork of mac-voice-isolator): handover

Last audited: v1.6.2 · 2026-12-16 · Solo rebrand session (Claude Opus 5.5, MacBook Pro)

## Start here
- **What this is:** Caleb's fork of `ilirhushi/mac-voice-isolator`, renamed **Solo** in 1.6.0: a menu bar app plus
  CoreAudio virtual mic ("Solo Microphone (Isolated)") that removes other voices (VoxLock / voice gates trained on
  his voice) and noise (DPDFNet) locally. Purpose: clean input for Raycast Dictation in a shared office.
- **State right now (16 Dec, 14:58):** **Solo 1.6.2 installed** (fixes 1.6.1's mic left open: after an app-only
  install the driver's 'viUs' count reads back nil, so macOS's reader list now decides; Zoom and Chrome named). Before that, **1.6.1 installed** on the MacBook Pro and in daily use (1.6.0 rebrand
  installed 15 Dec 23:13; Caleb confirmed Raycast on "Solo Microphone (Isolated)" and said the real panel "looks epic").
  1.6.1: switching Solo, Only my voice, its mode or the noise filter no longer shows a false "Mac busy" (counted as a
  switch-over); status reads "Ready · mic" (grey, meters only) or "Raycast listening · mic" (names the reading apps);
  `scripts/install.sh --app-only` updates just the app with no password (it always rebuilds and checks VERSION).
  - **Colleagues:** both in use: nearby colleague (fair) and the desk colleague's new 16 Dec recording (good, 0.65).
    Offline test (held-out halves of the training clips, shipped gate code): the desk colleague leaks ~0.8 s per 35 s
    whether trained or not (all at phrase starts, on loudness before any voice match; his best match 0.34 vs threshold
    0.43); training him costs the owner nothing (no vetoes, first-word loss unchanged). Continual learning: tested
    15 Dec, not worth building.
  - Installing with the driver from a session needs a `sudo -A` shim plus `SUDO_ASKPASS` (see project memory).
  - His settings carried from 1.5.0: Hollyland gain 5, mono, NC off; training "fair", threshold 0.43; one colleague
    in use as an other voice, the desk colleague's recording poor and unused (names only in the app's local data).
  - **F18 tail-saver** and gate settings as in 1.5.0 (onset 9 dB, veto margin -0.05, lapse after 2 vetoed windows,
    first match 0.30 with colleagues).
- **The Solo rebrand (1.6.0), all per Caleb's 15 Dec decisions in `docs/ideas.md`:** visible names only (bundle ID
  `agency.prompt-digital.VoiceIsolator`, Application Support folder, driver UID, executable, log subsystem and the
  upstream attribution unchanged, so permissions and training survive); icon 1C as vector (`tools/make_icon.swift`);
  menu bar glyph wave-in-circle (`MenuBarIcon.swift`); native panel and Settings with Solo green; "Only my voice" one
  row (modes, Off, Retrain, or "Train my voice" on an untrained mic); installers refuse while Raycast dictates
  (`scripts/raycast-guard.sh`) and refuse to touch another vendor's `Solo.app`. Renders: `docs/design/renders/`.
  Name clash check: GitHub app brumm/Solo shares the name; Caleb kept Solo.
- **Permissions in force (Caleb, 15 Dec; lapse once Solo is installed and checked):** never quit or replace the installed app while Raycast's dictation indicator shows; builders never show
  windows or menu bar items on screen (off-screen renders via `--render-ui <dir>` only).
- **Waiting on Caleb:** nothing required. No "Off" on the untrained-mic row: Caleb, 16 Dec 2026, "we can live without it".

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
- macOS reader list when the driver count is missing; Zoom/Chrome named in the status (v1.6.2)
- No false Mac busy on switch-overs, status names the listening app, install --app-only (v1.6.1)
- Solo rebrand: names, vector icon, menu bar glyph, native panel and Settings, installer Raycast guard, login-item move, off-screen renders (v1.6.0)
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
1. **Next:** install and check Solo 1.6.0 (above); then "Check my setup" (docs/ideas.md) if the readout and report stay ambiguous.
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
- Neural Engine/CoreML route tested 10 Dec: VoxLock runs ~6x slower and outputs NaN; not viable without re-exporting
  the model (days, high risk).
- Driver and app must be installed together: the new driver shows no mic until the app pings it.
- Gates delay audio 0.3 s: if an app stops reading right after the last word, that last 0.3 s is lost.
- Speaker gate: the first 0.5 s of fresh speech is let through on level alone, so a colleague as loud as Caleb leaks
  ~0.17 s at each start. Real office numbers still unknown.
- VoxLock is CPU heavy: ~62% of real time at 40 ms on an M1 Pro (4 threads). On a very busy Mac it can still fall
  behind; the app then shows "Processing can't keep up".
- Mic opens only when an app uses the virtual mic, so the first ~0.3 s after Raycast starts listening isn't captured.
- zsh shadows `log`: use `/usr/bin/log show --predicate 'subsystem == "agency.prompt-digital.VoiceIsolator"'`.
- If Solo Microphone (Isolated) becomes the system default input, pick the Hollyland explicitly in the app.

## Recent sessions
- 2026-12-16 (1.6.1 -> 1.6.2): found mic open 2 h+ after app-only install (driver count nil); Caleb's Zoom/Meet test
  named readers (zoom.us; Chrome helper unnamed); Tier A GO + 2 minors fixed. Next: offline voice-robustness tests once
  Caleb records 6 clips (Documents/Solo voice tests: normal, mumble, chewing, tired, upbeat, dictation bursts).
- 2026-12-16 (1.6.0 -> 1.6.1): Caleb's feedback: false Mac busy on toggle fixed, status wording (his pick, with app
  names), desk colleague leak test; Tier A review + one fix round; installed app-only.
- 2026-12-15 (evening, 1.5.0 -> 1.6.0): Solo rebrand. Name clash check; two builders in parallel (names/icons/installer,
  panel/Settings); Tier A and chunk reviews, one fix round incl. Caleb's one-row "Only my voice"; whole-branch review GO.
  Installed 23:13 (third password try; sudo shim needed). Push blocked by SSH key.
- Older sessions: git log and docs/fork/CHANGES.md.

## Open questions
- For Caleb: keep the mic open while the app runs (no start clipping, orange dot always on)? Default: no.
