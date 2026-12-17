#!/usr/bin/env bash
# Downloads everything the build needs. Run once; the app itself never goes online.
#   - libASPL (MIT), for the virtual microphone driver
#   - sherpa-onnx v2.0.3 static libraries for macOS arm64 (Apache-2.0)
#   - DPDFNet noise model and VoxLock voice isolation model (Apache-2.0)
#   - Silero VAD (MIT) and NVIDIA NeMo TitaNet-small speaker model (Apache-2.0), for the voice gates
#     (TitaNet since 1.7.0; the WeSpeaker ResNet34 speaker.onnx used until 1.6.3 is no longer fetched)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

SHERPA_VERSION="v2.0.3"
SHERPA_PKG="sherpa-onnx-${SHERPA_VERSION}-osx-arm64-static-no-tts-lib"
SHERPA_SHA="02d0059b66a8fcd20d711962943b37b59b499536077e6c3a42bb64c3d750455f"
MODELS_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/speech-enhancement-models"
DPDFNET_SHA="0b399f8a58dc4d70d8cd97541f5c39869406145193b957d00a03b66070944928"
VOXLOCK_SHA="bcb947f9e8676d3e963f6048b0088505c84f0843bfdc88cb26dde3264d81570b"
# The replay report uses the bundled copies (scripts/fetch-replay-models.sh fetches only Parakeet
# and a fallback speech detector).
GATE_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download"
VAD_SHA="9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"
# TitaNet-small: a fresh download matched the copy the 17 Dec offline tests used (1.7.0).
TITANET_SHA="ad4a1802485d8b34c722d2a9d04249662f2ece5d28a7a039063ca22f515a789e"
ASPL_COMMIT="47f688ed6bb637ab8b7f4b36864734b2b1f69b6b"  # libASPL v3.1.2; a tag can be moved, a commit can't

TMP="$ROOT/.downloads"
mkdir -p "$TMP"

fetch() { # url dest sha256
  if [[ -f "$2" ]] && echo "$3  $2" | shasum -a 256 -c --status; then
    return
  fi
  echo "Downloading $(basename "$2")..."
  curl -fL --progress-bar -o "$2.part" "$1"
  echo "$3  $2.part" | shasum -a 256 -c --status || { echo "Checksum mismatch for $2"; exit 1; }
  mv "$2.part" "$2"
}

# libASPL
if [[ ! -f Vendor/libASPL/include/aspl/Driver.hpp ]]; then
  echo "Cloning libASPL..."
  mkdir -p Vendor
  git clone --quiet --depth 1 --branch v3.1.2 https://github.com/gavv/libASPL.git Vendor/libASPL
fi
[[ "$(git -C Vendor/libASPL rev-parse HEAD)" == "$ASPL_COMMIT" ]] || {
  echo "libASPL is not at the pinned commit $ASPL_COMMIT. Delete Vendor/libASPL and retry."; exit 1; }

# sherpa-onnx static libraries
if [[ ! -f App/Vendor/sherpa-onnx/lib/libsherpa-onnx-c-api.a ]]; then
  fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/${SHERPA_VERSION}/${SHERPA_PKG}.tar.bz2" \
        "$TMP/${SHERPA_PKG}.tar.bz2" "$SHERPA_SHA"
  tar -xjf "$TMP/${SHERPA_PKG}.tar.bz2" -C "$TMP"
  mkdir -p App/Vendor/sherpa-onnx
  rm -rf App/Vendor/sherpa-onnx/lib
  mv "$TMP/${SHERPA_PKG}/lib" App/Vendor/sherpa-onnx/lib
fi

# Models
mkdir -p App/Vendor/models/voxlock
fetch "$MODELS_URL/dpdfnet2_48khz_hr.onnx" App/Vendor/models/dpdfnet2_48khz_hr.onnx "$DPDFNET_SHA"
if [[ ! -f App/Vendor/models/voxlock/chunk_int8.onnx ]]; then
  fetch "$MODELS_URL/sherpa-onnx-voxlock-int8.tar.bz2" "$TMP/sherpa-onnx-voxlock-int8.tar.bz2" "$VOXLOCK_SHA"
  tar -xjf "$TMP/sherpa-onnx-voxlock-int8.tar.bz2" -C "$TMP"
  cp "$TMP/sherpa-onnx-voxlock-int8/enroll.onnx" "$TMP/sherpa-onnx-voxlock-int8/chunk_int8.onnx" App/Vendor/models/voxlock/
fi

# Voice gate models: speech detector and speaker fingerprint (small, shipped in the app).
fetch "$GATE_URL/asr-models/silero_vad.onnx" App/Vendor/models/silero_vad.onnx "$VAD_SHA"
# A new file name on purpose (1.7.0): an old speaker.onnx (ResNet) can never be loaded as the new model.
# "recongition" is upstream's spelling of the release tag.
fetch "$GATE_URL/speaker-recongition-models/nemo_en_titanet_small.onnx" App/Vendor/models/speaker-titanet-small.onnx "$TITANET_SHA"

echo "Dependencies ready."
