#!/bin/zsh
# Unit test for 1.7.0's voice matcher files and per-model profiles (Tests/speaker_model_test.swift).
# Loads no models and makes no audio; it only links the app's sherpa-onnx static libraries, because
# VoiceProfile.swift and SherpaModels.swift need them to build. Writes only to a temp folder.
#   scripts/fetch-deps.sh   # once, for App/Vendor/sherpa-onnx
#   Tests/speaker_model_test.sh [work-dir]
set -euo pipefail
ROOT="${0:A:h:h}"
W="${1:-$(mktemp -d -t speaker_model_test)}"
mkdir -p "$W/mod"
V="$ROOT/App/Sources/VoiceIsolator"
cat > "$W/mod/module.modulemap" <<MAP
module CSherpaOnnx {
    header "$ROOT/App/Sources/CSherpaOnnx/include/CSherpaOnnx.h"
    export *
}
MAP
LIBS=(sherpa-onnx-c-api sherpa-onnx-core sherpa-onnx-fst sherpa-onnx-fstfar sherpa-onnx-kaldifst-core kaldi-decoder-core kaldi-hmm-gmm-core kaldi-native-fbank-core kaldi-native-io-core kissfft-float ssentencepiece_core utf8proc onnxruntime)
swiftc -parse-as-library -I "$W/mod" \
  "$V/SpeakerModel.swift" "$V/SherpaModels.swift" "$V/VoiceProfile.swift" "$V/VoiceGate.swift" "$V/Denoisers.swift" \
  "$V/MicMeter.swift" "$V/GateRules.swift" "$V/OtherVoices.swift" "$ROOT/Tests/speaker_model_test.swift" \
  -L "$ROOT/App/Vendor/sherpa-onnx/lib" ${LIBS/#/-l} -lc++ -framework AVFoundation \
  -o "$W/speaker_model_test"
"$W/speaker_model_test"
