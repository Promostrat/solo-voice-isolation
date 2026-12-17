#!/bin/zsh
# Imports his speaking-style clips into Solo (1.7.0), once, from the folder
# tools/record-voice-tests.command recorded them into:
#   "1 normal.wav" -> Dictating, "2 mumble.wav" -> Mumbling, "3 chewing.wav" -> Chewing,
#   "4 tired.wav" -> Tired, "5 drinking.wav" -> Drinking, "6 dictation bursts.wav" -> Dictation bursts.
# Other files in the folder are left alone. Each clip goes through the app's own
# `--import-voice-style` (the same level check, voice profile, guards and storage as recording the
# style in the training window); importing a kind again replaces it.
#
#   scripts/import-voice-styles.sh "<folder>" (--mic-name "<mic>" | --mic-uid <uid>)
#       [--app <Solo.app>] [--data-dir <folder>] [--no-relaunch]
#
# Refuses, importing nothing, while Raycast dictates (scripts/raycast-guard.sh) and while Solo runs
# (quit it from its menu when you're not dictating, then run this). Opens Solo again at the end,
# unless --no-relaunch or --data-dir (a test folder). Exit 0 when every clip was saved (some may
# be saved but not used: it says which and why), 1 when any clip failed (the others still import),
# 64 for a usage error.
set -uo pipefail
HERE="${0:A:h}"

usage() {
  echo "Usage: scripts/import-voice-styles.sh \"<folder>\" (--mic-name \"<mic>\" | --mic-uid <uid>) [--app <Solo.app>] [--data-dir <folder>] [--no-relaunch]" >&2
  exit 64
}

FOLDER="" MIC_FLAG="" MIC_VALUE="" APP="/Applications/Solo.app" DATA_DIR="" RELAUNCH=1
while (( $# > 0 )); do
  case "$1" in
    --mic-name|--mic-uid)
      [[ -z "$MIC_FLAG" && $# -ge 2 ]] || { echo "Give --mic-name or --mic-uid once, with a value." >&2; usage; }
      MIC_FLAG="$1"; MIC_VALUE="$2"; shift 2 ;;
    --app) [[ $# -ge 2 ]] || usage; APP="${2%/}"; shift 2 ;;
    --data-dir) [[ $# -ge 2 ]] || usage; DATA_DIR="$2"; RELAUNCH=0; shift 2 ;;
    --no-relaunch) RELAUNCH=0; shift ;;
    --*) echo "Unknown option. Nothing was imported." >&2; usage ;;
    *) [[ -z "$FOLDER" ]] || usage; FOLDER="$1"; shift ;;
  esac
done
[[ -n "$FOLDER" && -n "$MIC_FLAG" ]] || usage
[[ -d "$FOLDER" ]] || { echo "That folder doesn't exist. Nothing was imported." >&2; exit 1; }

BIN="$APP/Contents/MacOS/VoiceIsolator"
[[ -x "$BIN" ]] && LC_ALL=C grep -qaF -- "--import-voice-style" "$BIN" || {
  echo "No Solo with the speaking-style import found at $APP (install 1.7.0 or later first). Nothing was imported." >&2
  exit 1
}

# Solo writes the same files: it must not be running.
if pgrep -f -- "$BIN" >/dev/null 2>&1; then
  echo "Solo is running. Quit it from its menu when you're not dictating, then run this again. Nothing was imported." >&2
  exit 1
fi
[[ -f "$HERE/raycast-guard.sh" ]] || { echo "scripts/raycast-guard.sh is missing. Nothing was imported." >&2; exit 1; }
source "$HERE/raycast-guard.sh"
raycast_guard "$BIN" "Nothing was imported."

CLIPS=("1 normal|dictating" "2 mumble|mumbling" "3 chewing|chewing" "4 tired|tired" "5 drinking|drinking" "6 dictation bursts|bursts")
found=0
for c in "${CLIPS[@]}"; do [[ -f "$FOLDER/${c%%|*}.wav" ]] && found=$((found + 1)); done
(( found > 0 )) || { echo "None of the six clips (\"1 normal.wav\" ... \"6 dictation bursts.wav\") is in that folder. Nothing was imported." >&2; exit 1; }

EXTRA=()
[[ -n "$DATA_DIR" ]] && EXTRA=(--data-dir "$DATA_DIR")
used=() unused=() failed=() missing=()
for c in "${CLIPS[@]}"; do
  name="${c%%|*}" kind="${c##*|}" file="$FOLDER/${c%%|*}.wav"
  if [[ ! -f "$file" ]]; then missing+=("$name"); continue; fi
  echo "==> $name -> $kind"
  "$BIN" --import-voice-style "$file" --style "$kind" "$MIC_FLAG" "$MIC_VALUE" "${EXTRA[@]}"
  code=$?
  case "$code" in
    0) used+=("$kind") ;;
    3) unused+=("$kind") ;;
    *) failed+=("$kind") ;;
  esac
done

echo
echo "Used: ${used[*]:-none}"
(( ${#unused[@]} > 0 )) && echo "Saved but not used (see above for why): ${unused[*]}"
(( ${#failed[@]} > 0 )) && echo "FAILED, nothing saved for: ${failed[*]}" >&2
(( ${#missing[@]} > 0 )) && echo "Not in the folder: ${missing[*]}"
if (( RELAUNCH )); then
  echo "Opening Solo again."
  open "$APP"
fi
(( ${#failed[@]} == 0 ))
