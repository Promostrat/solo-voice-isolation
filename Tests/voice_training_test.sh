#!/bin/zsh
# Unit test for Settings > Voice training's main training item (1.7.1, Tests/voice_training_test.swift):
# deleting one mic's main training removes only that mic's recording and its profiles; which mics
# are listed. Pure: no models, no audio; writes only to a temp folder.
#   Tests/voice_training_test.sh [work-dir]
set -euo pipefail
ROOT="${0:A:h:h}"
W="${1:-$(mktemp -d -t voice_training_test)}"
mkdir -p "$W"
V="$ROOT/App/Sources/VoiceIsolator"
fail=0
# The file names VoiceSampleFiles removes are the ones VoiceProfileStore writes.
if ! grep -qF 'case owner = "voice-profile-"' "$V/VoiceProfile.swift" \
   || ! grep -qF 'profilePrefix = "voice-profile-"' "$V/VoiceTraining.swift"; then
  echo "FAIL: his profile's file prefix differs between VoiceProfileStore and VoiceSampleFiles"; fail=1
fi
# The app's delete goes through VoiceSampleFiles (one reader of these files).
if ! sed -n '/^enum VoiceSampleStore/,/^}/p' "$V/AppController.swift" | grep -qF 'files.delete(micUID:'; then
  echo "FAIL: VoiceSampleStore.delete doesn't use VoiceSampleFiles.delete"; fail=1
fi
swiftc -parse-as-library \
  "$V/SoloText.swift" "$V/SpeakerModel.swift" "$V/GateRules.swift" "$V/OtherVoices.swift" "$V/VoiceStyles.swift" \
  "$V/VoiceTraining.swift" "$ROOT/Tests/voice_training_test.swift" \
  -o "$W/voice_training_test"
"$W/voice_training_test" || fail=1
exit $fail
