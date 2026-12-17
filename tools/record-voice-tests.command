#!/bin/zsh
# Records Caleb's six voice-robustness clips straight from the Wireless microphone (the raw mic,
# not Solo's cleaned one) for the offline voice-recognition tests. Double-click to run.
# Clips go to ~/Desktop/Solo voice tests/ as 48 kHz mono WAV. They are personal recordings:
# never copy them into the repo.
# Needs sox (Homebrew). The first run may ask to let Terminal use the microphone: allow it.

MIC="Wireless microphone"
OUT="$HOME/Desktop/Solo voice tests"
SOX=/opt/homebrew/bin/sox
[ -x "$SOX" ] || SOX=$(command -v sox)

# name | seconds | what to do (read anything on screen while recording)
CLIPS=(
  "1 normal|30|Talk normally, the way you dictate."
  "2 mumble|30|Mumble: low, lazy, half-swallowed words."
  "3 chewing|30|Talk while chewing (gum or food)."
  "4 tired|30|Tired: slow, flat, low energy."
  "5 drinking|30|Talk between sips of a drink, and straight after swallowing."
  "6 dictation bursts|40|Short dictation bursts with pauses: a few words, stop, a few more."
)

bold=$'\e[1m'; dim=$'\e[2m'; red=$'\e[31m'; green=$'\e[32m'; off=$'\e[0m'

if [ -z "$SOX" ]; then
  echo "${red}sox isn't installed. Run: brew install sox${off}"; read -k1 "?Press any key to close."; exit 1
fi
mkdir -p "$OUT"

# Is the mic there?
if ! "$SOX" -q -t coreaudio "$MIC" -n trim 0 0.2 2>/dev/null; then
  echo "${red}Can't open \"$MIC\". Plug it in (and allow Terminal to use the microphone), then run this again.${off}"
  read -k1 "?Press any key to close."; exit 1
fi

clear
echo "${bold}Solo voice tests${off}: ${#CLIPS} clips from \"$MIC\", saved to:"
echo "  $OUT"
echo
echo "Sit at your desk as usual. For each clip: a 3-second countdown, then read anything on screen"
echo "in the style shown until the timer ends. While recording, r restarts the clip. After each one:"
echo "Enter = next, r = redo, q = quit. Clips already in the folder are skipped."
echo
read -k1 "?Press any key to start. "
echo

flush() {  # drop any keys pressed while we weren't asking (stops stacked Enters)
  local junk; while read -t 0 -k1 junk; do :; done
}

record() {  # name seconds file; r while recording restarts it, other keys are ignored
  local secs=$2 file=$3 key
  while true; do
    flush
    for n in 3 2 1; do printf "\r  Starting in ${bold}%d${off}...                    " $n; sleep 1; done
    "$SOX" -q -t coreaudio "$MIC" -c 1 -r 48000 -b 24 "$file" trim 0 "$secs" 2>/dev/null &
    local pid=$! start=$SECONDS restart=0
    while kill -0 $pid 2>/dev/null; do
      local left=$(( secs - (SECONDS - start) )); (( left < 0 )) && left=0
      printf "\r  ${red}● RECORDING${off}  ${bold}%2d s${off} left  ${dim}(r = restart)${off}   " $left
      if read -t 0.25 -k1 key && [[ "$key" == [rR] ]]; then
        kill $pid 2>/dev/null; wait $pid 2>/dev/null; rm -f "$file"; restart=1
        printf "\r  Restarting...                                        \n"; break
      fi
    done
    (( restart )) && continue
    wait $pid
    printf "\r  ${green}Done.${off}                                         \n"
    flush
    return
  done
}

level() {  # file -> "RMS -xx dBFS, peak -yy dBFS"
  "$SOX" "$1" -n stats 2>&1 | awk '/^RMS lev dB/{r=$4} /^Pk lev dB/{p=$4} END{printf "level %s dBFS, peak %s dBFS", r, p}'
}

i=0
for entry in "${CLIPS[@]}"; do
  i=$((i + 1))
  name=${entry%%|*}; rest=${entry#*|}; secs=${rest%%|*}; what=${rest#*|}
  file="$OUT/$name.wav"
  while true; do
    echo
    echo "${bold}Clip $i of ${#CLIPS}: $name${off} ($secs s)"
    echo "  $what"
    if [ -f "$file" ]; then
      echo "  ${dim}Already recorded: skipped (delete the file to record it again).${off}"
      break
    fi
    flush
    read -k1 "?  Press any key when ready. "; echo
    record "$name" "$secs" "$file"
    echo "  ${dim}$(level "$file")${off}"
    flush
    read -k1 "ans?  Enter = next, r = redo, q = quit: "; echo
    case "$ans" in
      r|R) continue ;;
      q|Q) echo "Stopped. Clips so far are in: $OUT"; read -k1 "?Press any key to close."; exit 0 ;;
      *) break ;;
    esac
  done
done

echo
echo "${green}${bold}All done.${off} Your clips are in: $OUT"
ls -1 "$OUT" | sed 's/^/  /'
echo
echo "Tell Claude they're ready."
read -k1 "?Press any key to close."
