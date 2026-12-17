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
# The app's delete goes through VoiceSampleFiles (one reader of these files), its profile path is
# VoiceProfileStore's own, and a build still running is stopped (forget) before the files go.
store="$(sed -n '/^enum VoiceSampleStore/,/^}/p' "$V/AppController.swift")"
del="$(sed -n '/static func delete(micUID: String)/,/^    }/p' <<< "$store")"
if ! grep -qF 'files.delete(micUID:' <<< "$del"; then
  echo "FAIL: VoiceSampleStore.delete doesn't use VoiceSampleFiles.delete"; fail=1
fi
if ! grep -qF 'VoiceProfileStore.url(key:' <<< "$store"; then
  echo "FAIL: VoiceSampleStore doesn't give VoiceSampleFiles VoiceProfileStore's profile path"; fail=1
fi
forget_line=$(grep -n 'VoiceProfileStore.forget(key:' <<< "$del" | head -1 | cut -d: -f1 || true)
files_line=$(grep -n 'files.delete(micUID:' <<< "$del" | head -1 | cut -d: -f1 || true)
if [[ -z "$forget_line" || -z "$files_line" || "$forget_line" -ge "$files_line" ]]; then
  echo "FAIL: VoiceSampleStore.delete must call VoiceProfileStore.forget(key:) before files.delete"; fail=1
fi
# The controller carries out VoiceTrainingDelete.effects (tested below), nothing of its own.
ctl="$(sed -n '/func deleteVoiceSample(micUID uid: String)/,/^    }/p' "$V/AppController.swift")"
for want in 'VoiceTrainingDelete.effects(' 'if effects.clearActive {' 'if effects.turnOff { onlyMyVoice = false }'; do
  if ! grep -qF "$want" <<< "$ctl"; then echo "FAIL: deleteVoiceSample doesn't use: $want"; fail=1; fi
done
if grep -qE 'activeInputUID *==|== *activeInputUID|voiceSamples.isEmpty' <<< "$ctl"; then
  echo "FAIL: deleteVoiceSample decides for itself instead of VoiceTrainingDelete.effects"; fail=1
fi
swiftc -parse-as-library \
  "$V/SoloText.swift" "$V/SpeakerModel.swift" "$V/GateRules.swift" "$V/OtherVoices.swift" "$V/VoiceStyles.swift" \
  "$V/VoiceTraining.swift" "$ROOT/Tests/voice_training_test.swift" \
  -o "$W/voice_training_test"
"$W/voice_training_test" || fail=1
exit $fail
