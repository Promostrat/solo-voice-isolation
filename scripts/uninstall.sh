#!/usr/bin/env bash
# Removes the app (every name it has had), the driver and the saved voice sample.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"

# Never cut off a dictation: quitting the app or restarting the audio system while Raycast
# dictates would lose his words. Asks an app binary that has the check (the installed Solo, or
# this repo's build), with the same rule the app's F18 tail-saver uses: exit 0 not dictating,
# 1 dictating, anything else couldn't tell. Anything but 0 stops before anything is removed.
raycast_guard() {
  local bin="" candidate code=0
  for candidate in "/Applications/Solo.app/Contents/MacOS/VoiceIsolator" "$HERE/Solo.app/Contents/MacOS/VoiceIsolator" \
                   "$HERE/../build/Solo.app/Contents/MacOS/VoiceIsolator"; do
    if [[ -x "$candidate" ]] && LC_ALL=C grep -qaF -- "--raycast-dictating" "$candidate"; then
      bin="$candidate"; break
    fi
  done
  if [[ -z "$bin" ]]; then
    echo "Can't check whether Raycast is dictating (no Solo app with the check found), so nothing was removed." >&2
    echo "Build it with scripts/build.sh, then run this again." >&2
    exit 1
  fi
  # At most 10 s (a hung check counts as "couldn't tell").
  perl -e 'alarm shift; exec @ARGV or exit 127' 10 "$bin" --raycast-dictating >/dev/null 2>&1 || code=$?
  case "$code" in
    0) ;;
    1) echo "Raycast is dictating; try again when it finishes." >&2; exit 1 ;;
    *) echo "Couldn't check whether Raycast is dictating, so nothing was removed; try again when it finishes." >&2; exit 1 ;;
  esac
}

echo "Tip: turn off Launch at login in the app's Settings before uninstalling, or remove it"
echo "afterwards in System Settings > General > Login Items."
echo "==> Admin password (to remove the driver)"
sudo -v
raycast_guard

osascript -e 'if application id "agency.prompt-digital.VoiceIsolator" is running then tell application id "agency.prompt-digital.VoiceIsolator" to quit' >/dev/null 2>&1 || true
osascript -e 'quit app "Mac Voice Isolator"' >/dev/null 2>&1 || true
rm -rf "/Applications/Solo.app" "/Applications/Mac Voice Isolator.app" "/Applications/Voice Isolator.app"
rm -rf "$HOME/Library/Application Support/VoiceIsolator"
defaults delete agency.prompt-digital.VoiceIsolator >/dev/null 2>&1 || true
tccutil reset Microphone agency.prompt-digital.VoiceIsolator >/dev/null 2>&1 || true
sudo rm -rf /Library/Audio/Plug-Ins/HAL/VoiceIsolator.driver
sudo killall coreaudiod || true
echo "Solo removed."
