#!/usr/bin/env bash
# Builds (scripts/build.sh, every time), then installs the driver (needs your admin password
# once) and the app.
#   scripts/install.sh             driver and app
#   scripts/install.sh --app-only  the app only: no admin password, no audio restart. Needs the
#                                  driver already installed (refuses otherwise).
set -euo pipefail
cd "$(dirname "$0")/.."

APP_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --app-only) APP_ONLY=1 ;;
    *) echo "Unknown option (only --app-only is known). Nothing was changed." >&2; exit 64 ;;
  esac
done

DRIVER="build/driver/VoiceIsolator.driver"
INSTALLED_DRIVER="/Library/Audio/Plug-Ins/HAL/VoiceIsolator.driver"
APP="build/Solo.app"
BIN="$APP/Contents/MacOS/VoiceIsolator"

# Shared guards (scripts/raycast-guard.sh): never replace another app called Solo, and never cut
# off a dictation. Raycast is asked again right before each step that would cut one off.
[[ -f scripts/raycast-guard.sh ]] || { echo "scripts/raycast-guard.sh is missing; nothing was changed." >&2; exit 1; }
source scripts/raycast-guard.sh
refuse_if_other_app "/Applications/Solo.app"

if [[ "$APP_ONLY" -eq 1 ]]; then
  # The app shows no mic without the driver: install both instead.
  if [[ ! -d "$INSTALLED_DRIVER" ]]; then
    echo "The Solo driver isn't installed, so --app-only can't be used. Run scripts/install.sh without it. Nothing was changed." >&2
    exit 1
  fi
  APP_STEP_DONE="Nothing was changed."
  QUIT_FAILED="Solo was asked to quit but is still running; nothing was replaced."
else
  APP_STEP_DONE="Driver updated, app not replaced."
  QUIT_FAILED="Solo was asked to quit but is still running; the driver was updated, the app not replaced."
fi

# Always build, so what gets installed is this checkout's code, never an older build left in
# build/. Then the built app must carry this checkout's version.
scripts/build.sh || { echo "The build failed. Nothing was changed." >&2; exit 1; }
WANT_VERSION="$(tr -d '[:space:]' < VERSION)"
BUILT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ -z "$WANT_VERSION" || "$BUILT_VERSION" != "$WANT_VERSION" ]]; then
  echo "The app in build/ doesn't match VERSION after the build. Nothing was changed." >&2
  exit 1
fi

if [[ "$APP_ONLY" -eq 0 ]]; then
  echo "==> Admin password (for the driver in /Library/Audio/Plug-Ins/HAL)"
  sudo -v
  raycast_guard "$BIN" "Nothing was changed."

  echo "==> Installing driver to /Library/Audio/Plug-Ins/HAL"
  sudo rm -rf "$INSTALLED_DRIVER"
  sudo cp -R "$DRIVER" /Library/Audio/Plug-Ins/HAL/
  sudo chown -R root:wheel "$INSTALLED_DRIVER"
  echo "==> Restarting the audio system (sound drops out for a second)"
  raycast_guard "$BIN" "The new driver is copied but not loaded yet (the audio system wasn't restarted), and the app wasn't replaced."
  sudo killall coreaudiod || true
  sleep 2
fi

echo "==> Installing app to /Applications"
# Quit by bundle id (every name the app has had), only if it's running so nothing is launched.
raycast_guard "$BIN" "$APP_STEP_DONE"
osascript -e 'if application id "agency.prompt-digital.VoiceIsolator" is running then tell application id "agency.prompt-digital.VoiceIsolator" to quit' >/dev/null 2>&1 || true
osascript -e 'quit app "Mac Voice Isolator"' >/dev/null 2>&1 || true
osascript -e 'quit app "Voice Isolator"' >/dev/null 2>&1 || true
# Make sure the old copy has really quit, so "Done" never leaves an old version running.
for _ in {1..20}; do
  pgrep -f '/(Mac Voice Isolator|Voice Isolator|Solo)\.app/Contents/MacOS/VoiceIsolator' >/dev/null || break
  sleep 0.5
done
if pgrep -f '/(Mac Voice Isolator|Voice Isolator|Solo)\.app/Contents/MacOS/VoiceIsolator' >/dev/null; then
  echo "$QUIT_FAILED Quit it from its menu, then run this again." >&2
  exit 1
fi
rm -rf "/Applications/Voice Isolator.app"       # name used before v1.0
rm -rf "/Applications/Mac Voice Isolator.app"   # name used before Solo
rm -rf "/Applications/Solo.app"                 # only ever this app (checked at the top)
cp -R "$APP" /Applications/
open "/Applications/Solo.app"

echo
echo "Done. Look for the Solo waveform icon in the menu bar,"
echo "then choose \"Solo Microphone (Isolated)\" as the mic in Raycast or your call app."
