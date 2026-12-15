#!/usr/bin/env bash
# Installs a downloaded release (prebuilt app + driver in this folder).
set -euo pipefail
cd "$(dirname "$0")"

APP="Solo.app"
DRIVER="VoiceIsolator.driver"
[[ -d "$APP" && -d "$DRIVER" ]] || { echo "Run this from the unzipped release folder."; exit 1; }
[[ "$(uname -m)" == "arm64" ]] || { echo "This build is for Apple Silicon Macs."; exit 1; }

# Downloaded files are quarantined; these are ad-hoc signed, not notarized.
xattr -dr com.apple.quarantine "$APP" "$DRIVER" 2>/dev/null || true

# Never cut off a dictation: restarting the audio system or quitting the app while Raycast
# dictates would lose his words. The bundled app binary answers with the same rule its F18
# tail-saver uses (Raycast's on-screen indicator): exit 0 not dictating, 1 dictating, anything
# else couldn't tell. Anything but 0 stops the install before anything is changed.
raycast_guard() {
  local bin="$1/Contents/MacOS/VoiceIsolator" code=0
  if [[ ! -x "$bin" ]] || ! LC_ALL=C grep -qaF -- "--raycast-dictating" "$bin"; then
    echo "Can't check whether Raycast is dictating (this release has no check), so nothing was changed." >&2
    exit 1
  fi
  # At most 10 s (a hung check counts as "couldn't tell").
  perl -e 'alarm shift; exec @ARGV or exit 127' 10 "$bin" --raycast-dictating >/dev/null 2>&1 || code=$?
  case "$code" in
    0) ;;
    1) echo "Raycast is dictating; try again when it finishes." >&2; exit 1 ;;
    *) echo "Couldn't check whether Raycast is dictating, so nothing was changed; try again when it finishes." >&2; exit 1 ;;
  esac
}

echo "==> Admin password (for the driver in /Library/Audio/Plug-Ins/HAL)"
sudo -v
raycast_guard "$APP"

echo "==> Installing driver to /Library/Audio/Plug-Ins/HAL"
sudo rm -rf "/Library/Audio/Plug-Ins/HAL/$DRIVER"
sudo cp -R "$DRIVER" /Library/Audio/Plug-Ins/HAL/
sudo chown -R root:wheel "/Library/Audio/Plug-Ins/HAL/$DRIVER"
echo "==> Restarting the audio system (sound drops out for a second)"
sudo killall coreaudiod || true
sleep 2

echo "==> Installing app to /Applications"
# By bundle id (every name the app has had), only if it's running so nothing is launched.
osascript -e 'if application id "agency.prompt-digital.VoiceIsolator" is running then tell application id "agency.prompt-digital.VoiceIsolator" to quit' >/dev/null 2>&1 || true
osascript -e 'quit app "Mac Voice Isolator"' >/dev/null 2>&1 || true
osascript -e 'quit app "Voice Isolator"' >/dev/null 2>&1 || true
rm -rf "/Applications/Voice Isolator.app"       # name used before v1.0
rm -rf "/Applications/Mac Voice Isolator.app"   # name used before Solo
rm -rf "/Applications/$APP"
cp -R "$APP" /Applications/
open "/Applications/$APP"

echo
echo "Done. Click the Solo waveform icon in the menu bar, train your voice,"
echo "then pick \"Solo Microphone (Isolated)\" as the mic in Raycast or your call app."
