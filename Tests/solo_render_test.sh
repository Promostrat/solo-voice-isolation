#!/bin/zsh
# Test of the off-screen UI renders (Solo rebrand, App/Sources/VoiceIsolator/UIRender.swift) and of
# the names he sees. Builds the app with SwiftPM, then runs the built binary with --render-ui into a
# temp folder: it must draw the real panel, Settings and training views to PNG at 2x, light and dark,
# and exit, without a controller, audio, driver ping, window on screen or menu bar item.
#   scripts/fetch-deps.sh   # once, for App/Vendor
#   Tests/solo_render_test.sh [out-dir]
set -euo pipefail
ROOT="${0:A:h:h}"
OUT="${1:-$(mktemp -d -t solo_render_test)}"
V="$ROOT/App/Sources/VoiceIsolator"
fail=0
check() { if ! eval "$1"; then echo "FAIL: $2"; fail=1; fi }

# 1. Code guards: the render path can't reach audio, the driver, the log or the screen.
R="$V/UIRender.swift"
check "[[ -f '$R' ]]" "UIRender.swift exists"
if [[ -f "$R" ]]; then
  for bad in 'AppController(' 'DriverHeartbeat' 'AudioPipeline' 'AudioDevices.' 'NSStatusItem' 'MenuBarExtra' \
             'orderFront' 'makeKey' 'activate(' 'Diag.' 'NSApp.run' '.run()' 'SMAppService' 'RawCaptureStore.shared'; do
    check "! grep -qF -- '$bad' '$R'" "UIRender.swift must not use $bad"
  done
fi
# The render flag is handled in the app's init before the driver ping and the controller.
A="$V/VoiceIsolatorApp.swift"
render_line=$(grep -n 'UIRender.runIfAsked' "$A" | head -1 | cut -d: -f1 || true)
ping_line=$(grep -n 'DriverHeartbeat.shared.start()' "$A" | head -1 | cut -d: -f1 || true)
ctrl_line=$(grep -n '= AppController()' "$A" | head -1 | cut -d: -f1 || true)
check "[[ -n '$render_line' && '$render_line' -lt '$ping_line' && '$render_line' -lt '$ctrl_line' ]]" \
  "--render-ui is handled before the driver ping and the controller"

# 2. Names he sees: no old app or mic name in the UI files' strings (comments are fine). The menu
#    bar icon's line is left out: that view moves to its own file in the icon work (chunk 1).
for f in VoiceIsolatorApp.swift MeterViews.swift OtherVoicesViews.swift DictationKeySection.swift; do
  check "! grep -v '^[[:space:]]*//' '$V/$f' | grep -qE '\"[^\"]*(Mac Voice Isolator|Voice Isolator Microphone)'" \
    "$f still shows an old name"
done
check "grep -qF 'SoloText.settingsTitle' '$A'" "Settings window is titled from SoloText"
check "grep -qF orderFrontStandardAboutPanel $V/*.swift && grep -qF 'c.showAbout()' '$A'" "Settings has an About Solo entry"
# "Only my voice" is one row (Caleb, 15 Dec 2026): no switch of its own; its pill and Train button
# come from the tested decision; the hints shown in two places come from one text.
check "! grep -qF 'Toggle(\"Only my voice\"' '$A'" "Only my voice must not have a switch"
check "grep -qF 'SoloText.onlyMyVoicePill(' '$A'" "the Only my voice row uses SoloText.onlyMyVoicePill"
check "grep -qF 'SoloText.chosenMic(' '$A'" "the mic pill uses SoloText.chosenMic"
check "grep -qF 'SoloText.micHint' '$A' && grep -qF 'SoloText.replayPrivacy' '$A'" "mic hint and replay privacy line shown from SoloText"
# Status wording (owner's choice, 16 Dec 2026, 1.6.1): from the tested texts, the old lines gone.
check "grep -qF 'SoloText.readyStatus(' '$A' && grep -qF 'SoloText.readyCaption' '$A' && grep -qF 'SoloText.listeningStatus(' '$A'" \
  "the grey and green status lines come from SoloText"
check "! grep -qF 'Mic on to show levels' '$A' && ! grep -qF '\"Listening · ' '$A'" "the old status wording is gone"
# (through ListeningNames, which looks a list up again while a reader has no name yet; review m5)
check "grep -qF 'listeningNames.update(' '$V/AppController.swift' && grep -qF 'ListeningApps.status(' '$V/MicDemand.swift'" "the green status names come from ListeningApps"
check "! grep -qF 'onlyMyVoiceInfoSample' '$R'" "the info popover render uses the real text, not a copy"
# Speaking styles (Caleb, 17 Dec 2026, 1.7.0): the training window's What to record menu and the
# Settings list come from the tested words; the panel's Only my voice row is unchanged (no style item).
check "grep -qF 'SoloText.whatToRecord' '$A' && grep -qF 'SoloText.stylesRecorded(' '$A' && grep -qF 'VoiceStylesPart(' '$A'" \
  "the training window's menu and the Settings styles list use SoloText"
check "! sed -n '/private var onlyMyVoiceRow/,/private var onlyMyVoiceChoice/p' '$A' | grep -qE 'VoiceStyle|showStyleTraining|chooseWhatToRecord|[Ss]peaking style'" \
  "the panel's Only my voice row has no speaking-style item"
check "grep -qF 'VoiceStyleText.settingsLine' '$R'" "the style renders use the app's own wording"
# Main training in Settings (Caleb, 17 Dec 2026, 1.7.1): the panel's menu holds only the ways and
# Off (no Retrain); Settings has the main training item, whose delete asks in the window, never
# through a modal alert.
row="$(sed -n '/private var onlyMyVoiceRow/,/private var onlyMyVoiceChoice/p' "$A")"
check "! grep -qiE 'retrain|extra:|deleteVoiceSample' <<< \"\$row\"" "the panel's Only my voice menu has no Retrain or delete"
check "[[ \$(grep -c 'showTraining(otherVoice: false)' <<< \"\$row\") -eq 1 ]]" "the panel row opens training only from Train my voice"
check "! grep -rqF 'retrainMyVoice' '$V'" "no Retrain my voice text left in the app"
check "grep -qF 'MainTrainingPart(' '$A' && grep -qF 'VoiceTrainingMics.list(' '$A'" "Settings lists each mic's main training"
check "grep -qF 'SoloText.deleteMainTrainingEffect' '$A' && grep -qF 'SoloText.mainTrainingMissing' '$A'" "the item's words come from SoloText"
check "! grep -qE 'NSAlert|\\.alert\\(|confirmationDialog' '$A'" "no modal alert for the delete confirmation"
# Both deletes of his training ask first, with the same in-window question (review item 2).
check "[[ \$(grep -c 'DeleteTrainingConfirmation(' '$A') -eq 2 ]]" "Settings and the training window both ask before deleting"
check "! grep -qE 'Button\\(\"Delete training for this mic\".*deleteVoiceSample' '$A'" "the window's delete button only asks"

# 3. The renders themselves.
if [[ $fail -eq 0 ]]; then
  (cd "$ROOT/App" && swift build -c release --arch arm64 2>&1 | tail -1)
  BIN="$(cd "$ROOT/App" && swift build -c release --arch arm64 --show-bin-path)/VoiceIsolator"
  mkdir -p "$OUT"
  "$BIN" --render-ui "$OUT" --icon "$ROOT/docs/design/solo-icon-1C-draft.png" --version "$(tr -d '[:space:]' < "$ROOT/VERSION")"
  for n in panel-listening panel-problem panel-busy panel-off panel-idle panel-only-my-voice-off panel-untrained-off \
           panel-long-name panel-unplugged panel-ready panel-two-apps panel-training-deleted settings settings-problem \
           settings-delete-confirm settings-delete-confirm-other-mic-trained settings-training-deleted \
           enrollment enrollment-delete-confirm info-popover \
           enrollment-style-new enrollment-style-recording enrollment-style-checking enrollment-style-in-use \
           enrollment-style-refused enrollment-style-untrained; do
    for m in light dark; do
      f="$OUT/$n-$m.png"
      check "[[ -s '$f' ]]" "missing render $f"
      if [[ -s "$f" ]]; then
        w=$(sips -g pixelWidth "$f" | awk '/pixelWidth/{print $2}')
        # The panel is 340 pt wide: 680 px at 2x.
        [[ $n == panel-* ]] && check "[[ '$w' -eq 680 ]]" "$f is $w px wide, expected 680 (340 pt at 2x)"
      fi
    done
  done
fi
if [[ $fail -eq 0 ]]; then echo "solo_render_test: all passed ($OUT)"; else echo "solo_render_test: failed"; exit 1; fi
