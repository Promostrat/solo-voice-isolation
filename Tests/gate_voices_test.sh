#!/bin/zsh
# What reaches the live speaker gate besides his training (1.7.0): the pure decisions
# (Tests/gate_voices_test.swift, App/Sources/VoiceIsolator/GateVoices.swift) and code guards that
# the controller really runs them at the right moments (AppController can't be built in a test: it
# needs the audio devices and the UI). No models are loaded and no audio is made; writes only to a
# temp folder. Links the app's sherpa-onnx static libraries because VoiceProfile.swift needs them.
#   scripts/fetch-deps.sh   # once, for App/Vendor/sherpa-onnx
#   Tests/gate_voices_test.sh [work-dir]
set -euo pipefail
ROOT="${0:A:h:h}"
W="${1:-$(mktemp -d -t gate_voices_test)}"
mkdir -p "$W/mod"
V="$ROOT/App/Sources/VoiceIsolator"
A="$V/AppController.swift"
fail=0
check() { if ! eval "$1"; then echo "FAIL: $2"; fail=1; fi }
body() { sed -n "/$1/,/^    }/p" "$A"; }

# 1. Code guards on the controller: the decisions come from GateVoices, and the steps run.
check "body 'private func gateVoiceRefs()' | grep -qF 'GateVoices.refs(activeMicKey: OtherVoiceStore.micKey(activeInputUID)'" \
  "the gate's colleagues and styles come from GateVoices.refs for the mic in use"
check "body 'private func checkVoiceStyles()' | grep -qF 'GateVoices.stylesToCheck('" "styles to check come from GateVoices.stylesToCheck"
check "body 'private func setVoiceCheck' | grep -qF 'after(.trainingChecked)'" "after his training's check the steps run"
check "body 'private func checkVoiceStyle(' | grep -qF 'after(.styleChecked)'" "after a style's check the steps run"
check "body 'private func finishStyleTraining' | grep -qF 'after(.styleChanged)'" "after a style is recorded the steps run"
check "body 'func deleteVoiceStyle' | grep -qF 'after(.styleChanged)'" "after a style is deleted the steps run"
check "body 'private func loadVoiceStyles' | grep -qF 'after(.stylesLoaded)'" "after the list loads the steps run"
check "body 'private func after(' | grep -qF 'steps.contains(.push) { pushOtherVoices() }'" "the push step pushes"
check "body 'private func after(' | grep -qF 'steps.contains(.checkStyles) { checkVoiceStyles() }'" "the check step checks"

# 2. The decisions.
cat > "$W/mod/module.modulemap" <<MAP
module CSherpaOnnx {
    header "$ROOT/App/Sources/CSherpaOnnx/include/CSherpaOnnx.h"
    export *
}
MAP
LIBS=(sherpa-onnx-c-api sherpa-onnx-core sherpa-onnx-fst sherpa-onnx-fstfar sherpa-onnx-kaldifst-core kaldi-decoder-core kaldi-hmm-gmm-core kaldi-native-fbank-core kaldi-native-io-core kissfft-float ssentencepiece_core utf8proc onnxruntime)
swiftc -parse-as-library -I "$W/mod" \
  "$V/SpeakerModel.swift" "$V/SherpaModels.swift" "$V/VoiceProfile.swift" "$V/VoiceGate.swift" "$V/Denoisers.swift" \
  "$V/MicMeter.swift" "$V/GateRules.swift" "$V/OtherVoices.swift" "$V/SoloText.swift" "$V/VoiceStyles.swift" \
  "$V/GateVoices.swift" "$ROOT/Tests/gate_voices_test.swift" \
  -L "$ROOT/App/Vendor/sherpa-onnx/lib" ${LIBS/#/-l} -lc++ -framework AVFoundation \
  -o "$W/gate_voices_test"
"$W/gate_voices_test" || fail=1
if [[ $fail -eq 0 ]]; then echo "gate_voices_test.sh: all passed"; else echo "gate_voices_test.sh: failed"; exit 1; fi
