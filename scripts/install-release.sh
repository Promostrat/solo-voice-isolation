#!/usr/bin/env bash
# Installs a downloaded release (prebuilt app + driver in this folder).
set -euo pipefail
cd "$(dirname "$0")"

APP="Solo.app"
DRIVER="VoiceIsolator.driver"
BIN="$APP/Contents/MacOS/VoiceIsolator"
[[ -d "$APP" && -d "$DRIVER" ]] || { echo "Run this from the unzipped release folder."; exit 1; }
[[ "$(uname -m)" == "arm64" ]] || { echo "This build is for Apple Silicon Macs."; exit 1; }

# Shared guards (raycast-guard.sh, beside this script): never replace another app called Solo,
# and never cut off a dictation. Raycast is asked again right before each step that would cut
# one off.
[[ -f raycast-guard.sh ]] || { echo "raycast-guard.sh is missing from this folder; nothing was changed." >&2; exit 1; }
source ./raycast-guard.sh
refuse_if_other_app "/Applications/$APP"

# Downloaded files are quarantined; these are ad-hoc signed, not notarized.
xattr -dr com.apple.quarantine "$APP" "$DRIVER" 2>/dev/null || true

echo "==> Admin password (for the driver in /Library/Audio/Plug-Ins/HAL)"
sudo -v
raycast_guard "$BIN" "Nothing was changed."

echo "==> Installing driver to /Library/Audio/Plug-Ins/HAL"
sudo rm -rf "/Library/Audio/Plug-Ins/HAL/$DRIVER"
sudo cp -R "$DRIVER" /Library/Audio/Plug-Ins/HAL/
sudo chown -R root:wheel "/Library/Audio/Plug-Ins/HAL/$DRIVER"
echo "==> Restarting the audio system (sound drops out for a second)"
raycast_guard "$BIN" "The new driver is copied but not loaded yet (the audio system wasn't restarted), and the app wasn't replaced."
sudo killall coreaudiod || true
sleep 2

echo "==> Installing app to /Applications"
# Quit by bundle id (every name the app has had), only if it's running so nothing is launched.
raycast_guard "$BIN" "Driver updated, app not replaced."
osascript -e 'if application id "agency.prompt-digital.VoiceIsolator" is running then tell application id "agency.prompt-digital.VoiceIsolator" to quit' >/dev/null 2>&1 || true
osascript -e 'quit app "Mac Voice Isolator"' >/dev/null 2>&1 || true
osascript -e 'quit app "Voice Isolator"' >/dev/null 2>&1 || true
# Make sure the old copy has really quit, so "Done" never leaves an old version running.
for _ in {1..20}; do
  pgrep -f '/(Mac Voice Isolator|Voice Isolator|Solo)\.app/Contents/MacOS/VoiceIsolator' >/dev/null || break
  sleep 0.5
done
if pgrep -f '/(Mac Voice Isolator|Voice Isolator|Solo)\.app/Contents/MacOS/VoiceIsolator' >/dev/null; then
  echo "The running app didn't quit within 10 s. Driver updated, app not replaced. Quit it from its menu, then run this again." >&2
  exit 1
fi
rm -rf "/Applications/Voice Isolator.app"       # name used before v1.0
rm -rf "/Applications/Mac Voice Isolator.app"   # name used before Solo
rm -rf "/Applications/$APP"                     # only ever this app (checked at the top)
cp -R "$APP" /Applications/
open "/Applications/$APP"

echo
echo "Done. Click the Solo waveform icon in the menu bar, train your voice,"
echo "then pick \"Solo Microphone (Isolated)\" as the mic in Raycast or your call app."
