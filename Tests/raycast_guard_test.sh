#!/bin/bash
# Test of the installers' shared guards (scripts/raycast-guard.sh), with fake app binaries in a
# temp folder: no real app, Raycast, sudo, driver or /Applications is touched, and the install
# scripts themselves are never run (only read). About 25 s (two cases wait out the 10 s limit).
#   Tests/raycast_guard_test.sh
# Exit codes of `VoiceIsolator --raycast-dictating`: 0 not dictating (carry on), 3 dictating,
# anything else couldn't tell. Everything but a clean 0 from a usable binary must refuse.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT/scripts/raycast-guard.sh"
TMP="$(mktemp -d -t raycast_guard_test)"
trap 'rm -rf "$TMP"' EXIT
fail=0
check() { if ! eval "$1"; then echo "FAIL: $2"; fail=1; fi }

[[ -f "$GUARD" ]] || { echo "FAIL: scripts/raycast-guard.sh is missing"; exit 1; }

# fake <name> <body> [mode]: an app bundle whose binary is a bash script. The marker comment
# stands in for the real binary's flag string (the guard greps for it).
fake() {
  local app="$TMP/$1/Solo.app" bin
  bin="$app/Contents/MacOS/VoiceIsolator"
  mkdir -p "$(dirname "$bin")"
  printf '#!/bin/bash\n%s\n' "$2" > "$bin"
  chmod "${3:-755}" "$bin"
  printf '%s\n' "$bin"
}
MARK='# --raycast-dictating'
OK=$(fake ok "$MARK
exit 0")
DICT=$(fake dict "$MARK
exit 3")
ONE=$(fake one "$MARK
exit 1")
TWO=$(fake two "$MARK
exit 2")
HANG=$(fake hang "$MARK
sleep 30")
TRAPALRM=$(fake trapalrm "$MARK
trap '' ALRM; sleep 15; exit 0")
CRASH=$(fake crash "$MARK
kill -SEGV \$\$")
NOFLAG=$(fake noflag "exit 0")
NOEXEC=$(fake noexec "$MARK
exit 0" 644)
MISSING="$TMP/missing/Solo.app/Contents/MacOS/VoiceIsolator"

# run_guard <binary>: sets OUT (stdout+stderr), CODE, SECS. Prints PROCEEDED if the guard returned.
run_guard() {
  local start end
  start=$(date +%s)
  OUT=$( (set -euo pipefail; source "$GUARD"; raycast_guard "$1" "Nothing was changed."; echo PROCEEDED) 2>&1 )
  CODE=$?
  end=$(date +%s)
  SECS=$((end - start))
}

# 1. Not dictating: carries on, says nothing.
run_guard "$OK"
check '[[ $CODE -eq 0 && "$OUT" == PROCEEDED ]]' "exit 0 proceeds quietly (got $CODE: $OUT)"

# 2. Dictating (3): refuses, says so, says nothing changed and what to do.
run_guard "$DICT"
check '[[ $CODE -ne 0 && "$OUT" != *PROCEEDED* ]]' "exit 3 refuses"
check '[[ "$OUT" == *"Raycast is dictating."* && "$OUT" == *"Nothing was changed."* && "$OUT" == *"Run this again when Raycast finishes."* ]]' \
  "exit 3 message (got: $OUT)"

# 3. Every other answer refuses as "couldn't tell".
for name in ONE TWO CRASH; do
  run_guard "${!name}"
  check '[[ $CODE -ne 0 && "$OUT" != *PROCEEDED* ]]' "$name refuses (got $CODE: $OUT)"
  check '[[ "$OUT" == *"Couldn'"'"'t tell whether Raycast is dictating."* && "$OUT" == *"Nothing was changed."* ]]' \
    "$name says couldn't tell (got: $OUT)"
  check '[[ "$OUT" != "Raycast is dictating."* ]]' "$name isn't reported as dictating"
done

# 4. A hang is stopped at the limit and refuses; ignoring SIGALRM doesn't outlast it (it would
# otherwise exit 0 after 15 s and let the install through).
for name in HANG TRAPALRM; do
  run_guard "${!name}"
  check '[[ $CODE -ne 0 && "$OUT" != *PROCEEDED* ]]' "$name refuses (got $CODE: $OUT)"
  check '[[ $SECS -ge 9 && $SECS -le 13 ]]' "$name stopped at about 10 s (took $SECS s)"
  check '[[ "$OUT" == *"Couldn'"'"'t tell"* ]]' "$name says couldn't tell (got: $OUT)"
done

# 5. No usable check: no flag, not executable, missing. Refuses without running anything.
for name in NOFLAG NOEXEC MISSING; do
  run_guard "${!name}"
  check '[[ $CODE -ne 0 && "$OUT" != *PROCEEDED* ]]' "$name refuses (got $CODE: $OUT)"
  check '[[ "$OUT" == *"Can'"'"'t check whether Raycast is dictating"* && "$OUT" == *"Nothing was changed."* ]]' \
    "$name says it can't check (got: $OUT)"
done

# 6. What has already been done is said plainly on a later refusal.
OUT=$( (source "$GUARD"; raycast_guard "$DICT" "Driver updated, app not replaced.") 2>&1 )
check '[[ "$OUT" == *"Driver updated, app not replaced."* && "$OUT" == *"Run this again when Raycast finishes."* ]]' \
  "later refusal says what's done (got: $OUT)"

# 7. The uninstaller's pick: the first usable binary, skipping unusable ones; none, none.
PICK=$( (source "$GUARD"; raycast_guard_first_usable "$MISSING" "$NOFLAG" "$NOEXEC" "$DICT" "$OK") )
check '[[ "$PICK" == "$DICT" ]]' "first usable candidate picked (got: $PICK)"
( source "$GUARD"; raycast_guard_first_usable "$MISSING" "$NOFLAG" >/dev/null ); code=$?
check '[[ $code -ne 0 ]]' "no usable candidate: status non-zero"

# 8. /Applications/Solo.app belonging to another app is never replaced or removed.
ours="$TMP/ours/Solo.app"; other="$TMP/other/Solo.app"; noplist="$TMP/noplist/Solo.app"
mkdir -p "$ours/Contents" "$other/Contents" "$noplist/Contents"
plist() { /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" "$1/Contents/Info.plist" >/dev/null; }
plist "$ours" agency.prompt-digital.VoiceIsolator
plist "$other" com.example.solo
for case in "ours:0" "other:1" "noplist:1" "absent:0"; do
  name="${case%%:*}"; want="${case##*:}"
  OUT=$( (set -euo pipefail; source "$GUARD"; refuse_if_other_app "$TMP/$name/Solo.app"; echo PROCEEDED) 2>&1 ); code=$?
  if [[ "$want" == 0 ]]; then
    check '[[ $code -eq 0 && "$OUT" == PROCEEDED ]]' "$name Solo.app: carries on (got $code: $OUT)"
  else
    check '[[ $code -ne 0 && "$OUT" == "$TMP/$name/Solo.app is another app; nothing was changed." ]]' \
      "$name Solo.app: refused (got $code: $OUT)"
  fi
done

# 9. The three scripts share this one guard (no copies), check before they change anything, and
# check again right before restarting the audio system and right before quitting the app.
for s in install.sh install-release.sh uninstall.sh; do
  f="$ROOT/scripts/$s"
  check '! grep -qE "^[[:space:]]*(raycast_guard|refuse_if_other_app)[[:space:]]*\(\)" "$f"' "$s defines no guard of its own"
  check 'grep -q "raycast-guard.sh" "$f"' "$s sources raycast-guard.sh"
  check '! grep -q "alarm shift" "$f"' "$s has no copy of the old timeout"
  first_change=$(grep -nE '^(sudo |rm |cp |xattr |osascript |defaults |tccutil )' "$f" | head -1 | cut -d: -f1)
  other_line=$(grep -n 'refuse_if_other_app "/Applications/' "$f" | head -1 | cut -d: -f1)
  guard_line=$(grep -nE '^raycast_guard ' "$f" | head -1 | cut -d: -f1)
  check '[[ -n "$other_line" && "$other_line" -lt "$first_change" ]]' "$s: another app's Solo.app refused before any change"
  check '[[ -n "$guard_line" && "$guard_line" -lt "$(grep -nE "^(sudo (rm|cp|killall)|rm |osascript )" "$f" | head -1 | cut -d: -f1)" ]]' \
    "$s: Raycast checked before anything is removed, copied, restarted or quit"
done
for s in install.sh install-release.sh; do
  f="$ROOT/scripts/$s"
  # The line before the audio restart, and before the first quit, is a guard call.
  before_kill=$(grep -B1 -E '^sudo killall coreaudiod' "$f" | head -1)
  before_quit=$(grep -B1 -E '^osascript ' "$f" | head -1)
  check '[[ "$before_kill" == raycast_guard* ]]' "$s: checks again right before restarting the audio system (got: $before_kill)"
  check '[[ "$before_quit" == raycast_guard* ]]' "$s: checks again right before quitting the app (got: $before_quit)"
done
# The release zip carries the guard beside the scripts that source it.
check 'grep -q "scripts/raycast-guard.sh" "$ROOT/.github/workflows/release.yml"' "release.yml packages raycast-guard.sh"

if [[ $fail -ne 0 ]]; then
  echo "raycast_guard_test: failures above"
  exit 1
fi
echo "raycast_guard_test: all passed"
