#!/usr/bin/env bash
# Removes the app (every name it has had), the driver and the saved voice sample.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"

# Shared guards (raycast-guard.sh, beside this script): never remove another app called Solo,
# and never cut off a dictation (asked of an app binary with the check: the installed Solo, a
# release folder's, or this repo's build).
[[ -f "$HERE/raycast-guard.sh" ]] || { echo "raycast-guard.sh is missing beside this script; nothing was removed." >&2; exit 1; }
source "$HERE/raycast-guard.sh"
refuse_if_other_app "/Applications/Solo.app"
BIN="$(raycast_guard_first_usable "/Applications/Solo.app/Contents/MacOS/VoiceIsolator" \
  "$HERE/Solo.app/Contents/MacOS/VoiceIsolator" "$HERE/../build/Solo.app/Contents/MacOS/VoiceIsolator")" || BIN=""

echo "Tip: turn off Launch at login in the app's Settings before uninstalling, or remove it"
echo "afterwards in System Settings > General > Login Items."
echo "==> Admin password (to remove the driver)"
sudo -v
raycast_guard "$BIN" "Nothing was removed."

osascript -e 'if application id "agency.prompt-digital.VoiceIsolator" is running then tell application id "agency.prompt-digital.VoiceIsolator" to quit' >/dev/null 2>&1 || true
osascript -e 'quit app "Mac Voice Isolator"' >/dev/null 2>&1 || true
rm -rf "/Applications/Solo.app" "/Applications/Mac Voice Isolator.app" "/Applications/Voice Isolator.app"
rm -rf "$HOME/Library/Application Support/VoiceIsolator"
defaults delete agency.prompt-digital.VoiceIsolator >/dev/null 2>&1 || true
tccutil reset Microphone agency.prompt-digital.VoiceIsolator >/dev/null 2>&1 || true
sudo rm -rf /Library/Audio/Plug-Ins/HAL/VoiceIsolator.driver
sudo killall coreaudiod || true
echo "Solo removed."
