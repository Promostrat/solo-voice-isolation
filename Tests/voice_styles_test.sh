#!/bin/zsh
# Unit test for his speaking styles (1.7.0, Tests/voice_styles_test.swift). Pure: no models, no
# audio; writes only to temp folders. Builds 1.6.3's OtherVoices.swift from git (commit 55e83c9,
# the last 1.6.3 commit), renamed, so the rollback probe runs 1.6.3's own clean-up sweep.
#   Tests/voice_styles_test.sh [work-dir]
set -euo pipefail
ROOT="${0:A:h:h}"
W="${1:-$(mktemp -d -t voice_styles_test)}"
mkdir -p "$W"
V="$ROOT/App/Sources/VoiceIsolator"
git -C "$ROOT" show 55e83c9:App/Sources/VoiceIsolator/OtherVoices.swift \
  | perl -pe 's/\b(OtherVoices|OtherVoiceRef|OtherVoiceInfo|OtherVoiceStore|OtherVoiceImportArguments)\b/${1}163/g' \
  > "$W/OtherVoices163.swift"
grep -q "struct OtherVoiceStore163" "$W/OtherVoices163.swift" || { echo "FAIL: couldn't prepare 1.6.3's OtherVoices.swift"; exit 1; }
swiftc -parse-as-library \
  "$V/SoloText.swift" "$V/SpeakerModel.swift" "$V/GateRules.swift" "$V/OtherVoices.swift" "$V/VoiceStyles.swift" \
  "$W/OtherVoices163.swift" "$ROOT/Tests/voice_styles_test.swift" \
  -o "$W/voice_styles_test"
"$W/voice_styles_test"
