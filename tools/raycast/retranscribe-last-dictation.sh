#!/bin/zsh

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title ReTranscribe Last Dictation
# @raycast.mode compact

# Optional parameters:
# @raycast.icon 🎙️
# @raycast.packageName Dictation
# @raycast.argument1 { "type": "text", "placeholder": "How many back (1 = latest)", "optional": true }
# @raycast.description Transcribes Raycast's latest dictation recording locally with MacWhisper (Parakeet v3) and copies the text.

# Backup for when Raycast's own transcription stalls or gives up. Raycast keeps every dictation's
# audio in the folder below; this transcribes one on this Mac (nothing goes to the cloud: the model
# is pinned to MacWhisper's local Parakeet v3, never its OpenAI options) and puts the text on the
# clipboard. Source: solo-voice-isolation/tools/raycast/ (Caleb, 17 Dec 2026).

DIR="$HOME/Library/Application Support/com.raycast.macos/dictation-recordings"
MW="/Applications/MacWhisper.app/Contents/MacOS/mw"
MODEL="parakeet-pro:nvidia_parakeet-v3"   # local only; never an openai:* model

N="${1:-1}"
[[ "$N" == <1-> ]] || { echo "Give a number: 1 = latest, 2 = the one before…"; exit 1; }
[[ -x "$MW" ]] || { echo "MacWhisper isn't installed (needs its mw tool)."; exit 1; }
[[ -d "$DIR" ]] || { echo "Raycast's dictation recordings folder isn't there."; exit 1; }

FILE=$(ls -t "$DIR"/*.wav 2>/dev/null | sed -n "${N}p")
[[ -n "$FILE" ]] || { echo "No Raycast dictation recording found."; exit 1; }
WHEN=$(stat -f '%Sm' -t '%H:%M' "$FILE")

ERR=$(mktemp -t retranscribe); trap 'rm -f "$ERR"' EXIT
run() { "$MW" transcribe --model "$MODEL" --language en --no-speakers --no-timestamps "$FILE" 2>"$ERR"; }

TEXT=$(run)
if [[ $? -ne 0 || -z "${TEXT//[[:space:]]/}" ]]; then
  # MacWhisper may not be running: start it in the background and try once more.
  open -g -a MacWhisper
  for i in {1..20}; do sleep 1; [[ -S "$HOME/Library/Application Support/MacWhisper/cli.sock" ]] && break; done
  sleep 2
  TEXT=$(run) || { echo "MacWhisper couldn't transcribe it: $(head -c 120 "$ERR")"; exit 1; }
fi

# One paragraph: drop the progress line, join MacWhisper's segment lines with spaces.
TEXT=$(print -r -- "$TEXT" | grep -v '^Transcribing ' | tr '\n' ' ' | tr -s ' ' | sed -E 's/([0-9])\. ([0-9])/\1.\2/g; s/([0-9])\. ([0-9])/\1.\2/g; s/^ +//; s/ +$//')
[[ -n "$TEXT" ]] || { echo "No speech found in the $WHEN dictation."; exit 1; }

print -rn -- "$TEXT" | pbcopy
echo "Copied $(print -r -- "$TEXT" | wc -w | tr -d ' ') words from the $WHEN dictation"
