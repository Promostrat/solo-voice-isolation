#!/bin/zsh
# Test of the speaking-style import (1.7.0): the app's `--import-voice-style` flag on synthetic
# `say` voices in a temp --data-dir (the real TitaNet-small and Silero models, no recordings of
# anyone), and scripts/import-voice-styles.sh with a logging stub app in a temp folder (its clip
# names, its refusals while Solo runs or Raycast dictates). Never touches the app's own folder,
# the installed app, Raycast or the Desktop clips. About 1 minute.
#   scripts/fetch-deps.sh   # once, for App/Vendor
#   Tests/voice_style_import_test.sh [work-dir]
set -uo pipefail
ROOT="${0:A:h:h}"
W="${1:-$(mktemp -d -t voice_style_import_test)}"
mkdir -p "$W"
fail=0
check() { if ! eval "$1"; then echo "FAIL: $2"; fail=1; fi }
perm() { stat -f '%Lp' "$1" 2>/dev/null; }

# ---------- 1. The script, with a stub app (no models, quick) ----------
SCRIPT="$ROOT/scripts/import-voice-styles.sh"
check "[[ -x '$SCRIPT' ]]" "scripts/import-voice-styles.sh exists and runs"
if [[ -x "$SCRIPT" ]]; then
  STUB_APP="$W/stub/Solo.app"
  STUB_BIN="$STUB_APP/Contents/MacOS/VoiceIsolator"
  mkdir -p "${STUB_BIN:h}"
  # The stub answers the Raycast check from $W/dictating (0 or 3) and logs every import.
  cat > "$STUB_BIN" <<STUB
#!/bin/bash
# --raycast-dictating --import-voice-style (flags the scripts look for)
if [[ "\$1" == "--raycast-dictating" ]]; then exit "\$(cat "$W/dictating" 2>/dev/null || echo 0)"; fi
printf '%s\n' "\$*" >> "$W/stub.log"
[[ "\$*" == *"--style tired"* ]] && exit 3
exit 0
STUB
  chmod 755 "$STUB_BIN"
  CLIPS="$W/clips folder"
  mkdir -p "$CLIPS"
  for n in "1 normal" "2 mumble" "3 chewing" "4 tired" "5 drinking" "6 dictation bursts" "colleague notes"; do
    : > "$CLIPS/$n.wav"
  done
  # A stub `open` first on PATH: records what the script would open (never the real app).
  mkdir -p "$W/bin"
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s/opened.log"\n' "$W" > "$W/bin/open"
  chmod 755 "$W/bin/open"
  export PATH="$W/bin:$PATH"
  rm -f "$W/opened.log"

  # 1a. Maps the six clips by name, in order; other files skipped; never relaunches with --no-relaunch.
  echo 0 > "$W/dictating"; rm -f "$W/stub.log"
  OUT=$("$SCRIPT" "$CLIPS" --mic-name "Wireless microphone" --app "$STUB_APP" --no-relaunch 2>&1); CODE=$?
  check "[[ $CODE -eq 0 ]]" "the script succeeds when every clip imports (got $CODE): $OUT"
  check "[[ \$(wc -l < '$W/stub.log') -eq 6 ]]" "six imports, one per clip"
  for pair in "1 normal.wav|dictating" "2 mumble.wav|mumbling" "3 chewing.wav|chewing" "4 tired.wav|tired" \
              "5 drinking.wav|drinking" "6 dictation bursts.wav|bursts"; do
    f="${pair%%|*}"; k="${pair##*|}"
    check "grep -qF -- '--import-voice-style $CLIPS/$f --style $k --mic-name Wireless microphone' '$W/stub.log'" "$f imports as $k"
  done
  check "! grep -qF 'colleague notes' '$W/stub.log'" "a file that isn't one of the six is never imported"
  check "[[ \$OUT == *'Saved but not used'* ]]" "a clip saved but not used (exit 3) is reported, not failed"
  check "[[ ! -e '$W/opened.log' ]]" "--no-relaunch: Solo is not opened"

  # 1a'. Without --no-relaunch it opens that app again at the end; with --data-dir (a test folder) it doesn't.
  "$SCRIPT" "$CLIPS" --mic-name "Wireless microphone" --app "$STUB_APP" >/dev/null 2>&1
  check "[[ \$(cat '$W/opened.log' 2>/dev/null) == '$STUB_APP' ]]" "opens Solo again by default"
  rm -f "$W/opened.log"
  "$SCRIPT" "$CLIPS" --mic-name "Wireless microphone" --app "$STUB_APP" --data-dir "$W/dd" >/dev/null 2>&1
  check "[[ ! -e '$W/opened.log' ]]" "--data-dir: Solo is not opened"
  check "grep -qF -- '--data-dir $W/dd' '$W/stub.log'" "--data-dir passes through"

  # 1b. Refuses while Raycast dictates: nothing imported.
  echo 3 > "$W/dictating"; rm -f "$W/stub.log"
  OUT=$("$SCRIPT" "$CLIPS" --mic-name "Wireless microphone" --app "$STUB_APP" --no-relaunch 2>&1); CODE=$?
  check "[[ $CODE -ne 0 && ! -e '$W/stub.log' ]]" "refuses while Raycast dictates, importing nothing ($CODE)"
  check "[[ \$OUT == *'Raycast is dictating'* ]]" "says Raycast is dictating"
  echo 0 > "$W/dictating"

  # 1c. Refuses while Solo runs (this app path running): nothing imported.
  RUN_APP="$W/running/Solo.app"; RUN_BIN="$RUN_APP/Contents/MacOS/VoiceIsolator"
  mkdir -p "${RUN_BIN:h}"; cp "$STUB_BIN" "$RUN_BIN"
  printf '#!/bin/bash\n# --raycast-dictating --import-voice-style\n[[ "$1" == "--raycast-dictating" ]] && exit 0\nsleep 20\n' > "$RUN_BIN"
  "$RUN_BIN" & RUN_PID=$!
  sleep 0.3
  rm -f "$W/stub.log"
  OUT=$("$SCRIPT" "$CLIPS" --mic-name "Wireless microphone" --app "$RUN_APP" --no-relaunch 2>&1); CODE=$?
  kill $RUN_PID 2>/dev/null; wait $RUN_PID 2>/dev/null
  check "[[ $CODE -ne 0 && \$OUT == *'Solo is running'* ]]" "refuses while Solo runs ($CODE): $OUT"

  # 1d. Argument errors: no mic, both mics, missing folder, no clips. Nothing imported.
  rm -f "$W/stub.log"
  "$SCRIPT" "$CLIPS" --app "$STUB_APP" --no-relaunch >/dev/null 2>&1; check "[[ $? -eq 64 ]]" "no mic: usage error"
  "$SCRIPT" "$CLIPS" --mic-name A --mic-uid B --app "$STUB_APP" --no-relaunch >/dev/null 2>&1; check "[[ $? -eq 64 ]]" "both mic flags: usage error"
  "$SCRIPT" "$W/nope" --mic-name A --app "$STUB_APP" --no-relaunch >/dev/null 2>&1; check "[[ $? -ne 0 ]]" "missing folder refused"
  mkdir -p "$W/empty"
  "$SCRIPT" "$W/empty" --mic-name A --app "$STUB_APP" --no-relaunch >/dev/null 2>&1; check "[[ $? -ne 0 ]]" "a folder without the clips refused"
  check "[[ ! -e '$W/stub.log' ]]" "nothing imported on any argument error"

  # 1e. A clip that fails doesn't stop the others; the script then exits non-zero.
  cat > "$STUB_BIN" <<STUB
#!/bin/bash
# --raycast-dictating --import-voice-style
if [[ "\$1" == "--raycast-dictating" ]]; then exit 0; fi
printf '%s\n' "\$*" >> "$W/stub.log"
[[ "\$*" == *"--style chewing"* ]] && exit 65
exit 0
STUB
  rm -f "$W/stub.log"
  OUT=$("$SCRIPT" "$CLIPS" --mic-uid U1 --app "$STUB_APP" --no-relaunch 2>&1); CODE=$?
  check "[[ $CODE -ne 0 && \$(wc -l < '$W/stub.log') -eq 6 ]]" "one failed clip: the other five still import, and it says so ($CODE)"
  check "grep -qF -- '--mic-uid U1' '$W/stub.log'" "--mic-uid passes through"
fi

# ---------- 2. The app's --import-voice-style on synthetic voices ----------
[[ -f "$ROOT/App/Vendor/models/speaker-titanet-small.onnx" ]] || { echo "FAIL: models missing (run scripts/fetch-deps.sh)"; exit 1; }
(cd "$ROOT/App" && swift build -c release --arch arm64 2>&1 | tail -1)
BIN="$(cd "$ROOT/App" && swift build -c release --arch arm64 --show-bin-path)/VoiceIsolator"
# The CLI finds the models in its bundle; give the bare binary a bundle-like folder.
B="$W/bundle/Solo.app/Contents"
mkdir -p "$B/MacOS" "$B/Resources"
cp "$BIN" "$B/MacOS/VoiceIsolator"
rm -rf "$B/Resources/Models"; cp -R "$ROOT/App/Vendor/models" "$B/Resources/Models"
APPBIN="$B/MacOS/VoiceIsolator"

T1="Okay, so here is where I have got to today. I spent most of the morning going through emails and tidying up the project notes, and I think we are in pretty good shape. There are still a couple of things I want to check before we send anything out."
T2="We have got the team catch up at ten, then I am out for lunch. If anyone needs the figures from last week, they are in the shared folder under this month. I still have to call the printer about the brochures."
T3="The delivery came early this morning, so the boxes are stacked by the back door. Let me know if the new chairs are any better than the old ones, because I could not tell the difference at all."
mk() { [[ -f "$W/$1.wav" ]] || { say -v "$2" -r "$3" -o "$W/$1.aiff" "$4" && afconvert -f WAVE -d LEF32@48000 -c 1 "$W/$1.aiff" "$W/$1.wav" && rm "$W/$1.aiff"; }; }
mk owner Fred 165 "$T1 $T2"
mk mumble Fred 120 "$T3 $T1"
mk mumble2 Fred 135 "$T2 $T3"
mk colleague Ralph 165 "$T2 $T3"

D="$W/data"; rm -rf "$D"; mkdir -p "$D"
MIC="synthetic-test-mic"
# His own training on that mic: raw 48 kHz float, named as the app names it (FNV-1a 64 of the UID).
cat > "$W/rawf32.swift" <<'SW'
import AVFoundation
let a = CommandLine.arguments
let f = try! AVAudioFile(forReading: URL(fileURLWithPath: a[1]))
let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
try! f.read(into: buf)
var h: UInt64 = 0xcbf29ce484222325
for b in a[3].utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
let out = URL(fileURLWithPath: a[2]).appendingPathComponent(String(format: "voice-sample-48k-%016llx.f32", h))
try! Data(buffer: UnsafeBufferPointer(start: buf.floatChannelData![0], count: Int(buf.frameLength))).write(to: out)
print(String(format: "%016llx", h))
SW
swiftc -O "$W/rawf32.swift" -o "$W/rawf32" 2>/dev/null
KEY=$("$W/rawf32" "$W/owner.wav" "$D" "$MIC")
check "[[ -s '$D/voice-sample-48k-$KEY.f32' ]]" "synthetic owner training written"

# 2a. Refusals change nothing.
"$APPBIN" --import-voice-style "$W/mumble.wav" --style shouting --mic-uid "$MIC" --data-dir "$D" >/dev/null 2>&1
check "[[ $? -eq 64 ]]" "an unknown style is a usage error"
"$APPBIN" --import-voice-style "$W/mumble.wav" --style mumbling --mic-uid "untrained-mic" --data-dir "$D" >"$W/o.txt" 2>&1; CODE=$?
check "[[ $CODE -eq 65 ]] && grep -q \"isn't trained on that mic\" '$W/o.txt'" "no training on that mic: refused ($CODE)"
check "[[ ! -e '$D/voice-styles.json' ]]" "nothing stored after refusals"

# 2b. A colleague, then a style: saved, its profile in the model folder, guards run.
"$APPBIN" --import-other-voice "$W/colleague.wav" --mic-uid "$MIC" --label "Colleague 1" --data-dir "$D" >/dev/null 2>&1
"$APPBIN" --import-voice-style "$W/mumble.wav" --style mumbling --mic-uid "$MIC" --data-dir "$D" >"$W/o.txt" 2>&1; CODE=$?
cat "$W/o.txt"
check "[[ $CODE -eq 0 || $CODE -eq 3 ]]" "style import saved (exit $CODE)"
REC="$D/voice-style-48k-$KEY-mumbling.f32"
check "[[ -s '$REC' && \$(perm '$REC') == 600 ]]" "the recording is stored owner-only"
check "[[ -s '$D/voice-styles.json' && \$(perm '$D/voice-styles.json') == 600 ]]" "the list is stored owner-only"
check "[[ \$(ls '$D/profiles-titanet-small' | grep -c '^voice-style-profile-') -eq 1 ]]" "its profile is in the model folder"
check "[[ \$(ls '$D/profiles-titanet-small' | grep -c '^voice-profile-') -eq 1 ]]" "his training's profile was built there too"
check "! ls '$D' | grep -q '^voice-style-profile-'" "no style profile at the top level"
check "grep -q 'speaking style mumbling imported on the given mic' '$D/diagnostics.log'" "logged by kind"
check "! grep -q 'Colleague 1' '$D/diagnostics.log'" "the log never has the colleague's label"

# 2c. Re-importing the kind replaces it: one recording, one style profile.
"$APPBIN" --import-voice-style "$W/mumble2.wav" --style mumbling --mic-uid "$MIC" --data-dir "$D" >"$W/o.txt" 2>&1; CODE=$?
check "[[ ($CODE -eq 0 || $CODE -eq 3) ]] && grep -q 'replacing the earlier recording' '$W/o.txt'" "re-import replaces ($CODE)"
check "[[ \$(ls '$D' | grep -c '^voice-style-48k-') -eq 1 ]]" "still one recording"
check "[[ \$(ls '$D/profiles-titanet-small' | grep -c '^voice-style-profile-') -eq 1 ]]" "still one style profile (the old one removed)"
check "! ls '$D' | grep -q '^other-voice-.*style'" "no style file under the 1.6.3 sweep's prefix"

if [[ $fail -eq 0 ]]; then echo "voice_style_import_test: all passed ($W)"; else echo "voice_style_import_test: failed"; exit 1; fi
