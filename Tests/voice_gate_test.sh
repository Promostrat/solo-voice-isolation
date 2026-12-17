#!/bin/zsh
# Gate-level test of "other voices to reject" (1.5.0) and speaking styles (1.7.0) on the real
# VoiceGate, the real speech models (App/Vendor/models: silero_vad.onnx and, since 1.7.0, the
# TitaNet-small voice matcher speaker-titanet-small.onnx) and synthetic voices made with macOS
# `say` (no recordings of anyone).
# Builds with swiftc against the app's sherpa-onnx static libraries; writes only to a temp folder.
#   scripts/fetch-deps.sh   # once, for App/Vendor
#   Tests/voice_gate_test.sh [work-dir]
# Needs the repo's git history (commit 7cba1ea). Takes about 2 to 3 minutes (each 1 s voice match runs the real embedder).
set -euo pipefail
ROOT="${0:A:h:h}"
[[ -f "$ROOT/App/Vendor/models/speaker-titanet-small.onnx" ]] || { echo "FAIL: App/Vendor/models/speaker-titanet-small.onnx is missing (run scripts/fetch-deps.sh)"; exit 1; }
W="${1:-$(mktemp -d -t voice_gate_test)}"
mkdir -p "$W/mod"
V="$ROOT/App/Sources/VoiceIsolator"
cat > "$W/mod/module.modulemap" <<MAP
module CSherpaOnnx {
    header "$ROOT/App/Sources/CSherpaOnnx/include/CSherpaOnnx.h"
    export *
}
MAP
T1="Okay, so here is where I have got to today. I spent most of the morning going through emails and tidying up the project notes, and I think we are in pretty good shape. There are still a couple of things I want to check before we send anything out, mostly the numbers on the second page and the dates in the plan."
T2="We have got the team catch up at ten, then I am out for lunch. If anyone needs the figures from last week, they are in the shared folder under this month. I still have to call the printer about the brochures, and someone should water the plants before Friday."
T3="The delivery came early this morning, so the boxes are stacked by the back door. Let me know if the new chairs are any better than the old ones, because I could not tell the difference at all, and the meeting room still smells of paint."
for v in Fred Ralph; do
  i=1
  for t in "$T1 $T2" "$T3 $T2" "$T2 $T3"; do
    [[ -f "$W/$v$i.wav" ]] || { say -v $v -r 165 -o "$W/$v$i.aiff" "$t" && afconvert -f WAVE -d LEF32@48000 -c 1 "$W/$v$i.aiff" "$W/$v$i.wav" && rm "$W/$v$i.aiff"; }
    i=$((i+1))
  done
done
# The 1.4.2 gate (commit 7cba1ea) with the onset set to 9 dB, renamed, for the byte-identity
# check: with no colleagues trained, 1.5.0's speaker gate must output exactly what it did.
git -C "$ROOT" show 7cba1ea:App/Sources/VoiceIsolator/VoiceGate.swift \
  | sed 's/static let firstMomentsWindowDB: Float = 12/static let firstMomentsWindowDB: Float = 9/' \
  | perl -pe 's/\bVoiceGate\b/VoiceGate142/g; s/\bIsolationMode\b/IsolationMode142/g; s/\bIsolationStage\b/IsolationStage142/g' \
  > "$W/VoiceGate142.swift"
grep -q "firstMomentsWindowDB: Float = 9" "$W/VoiceGate142.swift" || { echo "FAIL: couldn't prepare the 1.4.2 gate"; exit 1; }
LIBS=(sherpa-onnx-c-api sherpa-onnx-core sherpa-onnx-fst sherpa-onnx-fstfar sherpa-onnx-kaldifst-core kaldi-decoder-core kaldi-hmm-gmm-core kaldi-native-fbank-core kaldi-native-io-core kissfft-float ssentencepiece_core utf8proc onnxruntime)
swiftc -O -parse-as-library -I "$W/mod" \
  "$V/SpeakerModel.swift" "$V/VoiceGate.swift" "$V/VoiceProfile.swift" "$V/SherpaModels.swift" "$V/Denoisers.swift" "$V/MicMeter.swift" \
  "$V/GateRules.swift" "$V/OtherVoices.swift" "$V/SoloText.swift" "$V/VoiceStyles.swift" "$W/VoiceGate142.swift" "$ROOT/Tests/voice_gate_test.swift" \
  -L "$ROOT/App/Vendor/sherpa-onnx/lib" ${LIBS/#/-l} -lc++ -framework AVFoundation \
  -o "$W/voice_gate_test"
"$W/voice_gate_test" "$ROOT/App/Vendor/models" "$W"
