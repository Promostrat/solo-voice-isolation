#!/bin/bash
# Test of the installers' shared guards (scripts/raycast-guard.sh), with fake app binaries in a
# temp folder: no real app, Raycast, sudo, driver or /Applications is touched. The install scripts
# are read; install.sh is also run, as a sandboxed copy with logging stubs for every command that
# could change anything (section 12). About 25 s (two cases wait out the 10 s limit).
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
  # Steps may sit indented inside a block (install.sh's driver block, 1.6.1).
  first_change=$(grep -nE '^[[:space:]]*(sudo |rm |cp |xattr |osascript |defaults |tccutil )' "$f" | head -1 | cut -d: -f1)
  other_line=$(grep -n 'refuse_if_other_app "/Applications/' "$f" | head -1 | cut -d: -f1)
  guard_line=$(grep -nE '^[[:space:]]*raycast_guard ' "$f" | head -1 | cut -d: -f1)
  check '[[ -n "$other_line" && "$other_line" -lt "$first_change" ]]' "$s: another app's Solo.app refused before any change"
  check '[[ -n "$guard_line" && "$guard_line" -lt "$(grep -nE "^[[:space:]]*(sudo (rm|cp|killall)|rm |osascript )" "$f" | head -1 | cut -d: -f1)" ]]' \
    "$s: Raycast checked before anything is removed, copied, restarted or quit"
done
for s in install.sh install-release.sh; do
  f="$ROOT/scripts/$s"
  # The line before the audio restart, and before the first quit, is a guard call.
  before_kill=$(grep -B1 -E '^[[:space:]]*sudo killall coreaudiod' "$f" | head -1 | sed -E 's/^[[:space:]]+//')
  before_quit=$(grep -B1 -E '^osascript ' "$f" | head -1)
  check '[[ "$before_kill" == raycast_guard* ]]' "$s: checks again right before restarting the audio system (got: $before_kill)"
  check '[[ "$before_quit" == raycast_guard* ]]' "$s: checks again right before quitting the app (got: $before_quit)"
done

# 10. install.sh --app-only (1.6.1): no driver copy, no audio restart, no sudo at all; the
# ownership check, the Raycast guard before quitting, the wait for the old app to quit, the copy
# and the open all still run; refuses (before any change) if no driver is installed.
f="$ROOT/scripts/install.sh"
code_lines() { grep -nE "$1" "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | cut -d: -f1; }
check 'grep -qE "^[[:space:]]*--app-only\)[[:space:]]*APP_ONLY=1" "$f"' "install.sh takes --app-only"
check 'grep -qE "^[[:space:]]*\*\).*Nothing was changed.*exit" "$f"' "install.sh refuses an unknown option before doing anything"
drv_start=$(grep -nE '^if \[\[ "\$APP_ONLY" -eq 0 \]\]; then$' "$f" | head -1 | cut -d: -f1)
drv_end=$(awk -v s="${drv_start:-0}" 'NR > s && /^fi$/ { print NR; exit }' "$f")
check '[[ -n "$drv_start" && -n "$drv_end" ]]' "install.sh has a driver block skipped by --app-only"
if [[ -n "$drv_start" && -n "$drv_end" ]]; then
  # Everything that needs the password or touches the audio system is inside the driver block.
  for n in $(code_lines '(^|[[:space:];&|(])sudo([[:space:]]|$)|killall|chown|cp -R "\$DRIVER"|rm -rf "\$INSTALLED_DRIVER"'); do
    check '[[ $n -gt $drv_start && $n -lt $drv_end ]]' "install.sh line $n (sudo, driver or audio restart) runs with --app-only"
  done
  check '[[ -n "$(code_lines "sudo killall coreaudiod")" ]]' "install.sh still restarts the audio system without --app-only"
  # The app steps are shared: after the driver block, not inside any APP_ONLY branch.
  for pat in '^raycast_guard "\$BIN"' '^osascript ' '^  pgrep -f ' '^rm -rf "/Applications/Solo.app"' '^cp -R "\$APP" /Applications/' '^open "/Applications/Solo.app"'; do
    n=$(grep -nE "$pat" "$f" | head -1 | cut -d: -f1)
    check '[[ -n "$n" && $n -gt $drv_end ]]' "install.sh: app step /$pat/ missing or not shared with --app-only"
  done
  # Waits for the old app to quit between quitting it and replacing it.
  q=$(grep -nE '^osascript ' "$f" | tail -1 | cut -d: -f1)
  w=$(grep -nE 'pgrep -f' "$f" | head -1 | cut -d: -f1)
  r=$(grep -nE '^rm -rf "/Applications/Solo.app"' "$f" | head -1 | cut -d: -f1)
  check '[[ -n "$w" && $q -lt $w && $w -lt $r ]]' "install.sh waits for the old app to quit before replacing it"
  # The ownership check runs for both, first; the missing-driver refusal comes before any change.
  other_line=$(grep -n '^refuse_if_other_app "/Applications/Solo.app"' "$f" | head -1 | cut -d: -f1)
  first_if=$(grep -nE '^if \[\[ "\$APP_ONLY"' "$f" | head -1 | cut -d: -f1)
  check '[[ -n "$other_line" && -n "$first_if" && $other_line -lt $first_if ]]' "install.sh: ownership check runs before either path"
  miss=$(grep -nE '^[[:space:]]*if \[\[ ! -d "\$INSTALLED_DRIVER" \]\]; then' "$f" | head -1 | cut -d: -f1)
  first_change=$(grep -nE '^[[:space:]]*(sudo |rm |cp |osascript |scripts/build.sh|\[\[ -d "\$APP" \]\] \|\| scripts/build.sh)' "$f" | head -1 | cut -d: -f1)
  check '[[ -n "$miss" && $miss -lt $first_change && $miss -lt $drv_start ]]' "install.sh --app-only refuses without a driver before any change"
  check 'grep -qE "^INSTALLED_DRIVER=\"/Library/Audio/Plug-Ins/HAL/VoiceIsolator.driver\"$" "$f"' "install.sh checks the installed driver's real path"
  check 'awk -v m="$miss" "NR > m && NR <= m + 3" "$f" | grep -qE "exit 1"' "install.sh --app-only exits when the driver is missing"
fi
# 11. install.sh always builds first (review, 1.6.1): never an older build left in build/. The
# build runs, unconditionally, before anything changes, for both paths; then the built app's
# version must be VERSION's, or it refuses before any change.
build_lines=$(code_lines 'scripts/build\.sh')
build_line=$(grep -nE '^scripts/build\.sh( |$)' "$f" | head -1 | cut -d: -f1)
check '[[ -n "$build_line" ]]' "install.sh runs scripts/build.sh unconditionally (at the top level, not inside an if)"
check '[[ "$(printf "%s\n" $build_lines | grep -c .)" -eq 1 ]]' "install.sh calls scripts/build.sh exactly once (no conditional build left): lines $build_lines"
check '! grep -qE "(\|\||&&)[[:space:]]*scripts/build\.sh" "$f"' "install.sh has no conditional build"
first_real_change=$(grep -nE '^[[:space:]]*(sudo |rm |cp |osascript |open )' "$f" | head -1 | cut -d: -f1)
version_line=$(grep -nE 'CFBundleShortVersionString' "$f" | head -1 | cut -d: -f1)
check '[[ -n "$build_line" && -n "$first_real_change" && $build_line -lt $first_real_change ]]' "install.sh builds before anything changes"
check '[[ -n "$version_line" && $version_line -gt ${build_line:-0} && $version_line -lt ${first_real_change:-0} ]]' \
  "install.sh checks the built version after the build and before any change"
check 'grep -qE "< VERSION" "$f"' "install.sh compares with the VERSION file"
other_line=$(grep -n '^refuse_if_other_app "/Applications/Solo.app"' "$f" | head -1 | cut -d: -f1)
check '[[ -n "$build_line" && $other_line -lt $build_line && $miss -lt $build_line ]]' "install.sh refuses another app's Solo.app and a missing driver before building"
check 'grep -qF "Solo was asked to quit but is still running; nothing was replaced." "$f"' "install.sh --app-only says the old app is still running and nothing was replaced"

# 12. The same, run: a sandboxed copy of install.sh with every command that could change
# anything (sudo, rm, cp, osascript, killall, open, pgrep, sleep) replaced by a logging stub, and
# a fake build.sh. Paths are pointed into the sandbox too; nothing outside it is touched.
# run_install <name> <build version|FAIL> [args...]: sets OUT, CODE, CALLS.
run_install() {
  local name="$1" ver="$2" sb="$TMP/install/$1"
  shift 2
  mkdir -p "$sb/repo/scripts" "$sb/bin" "$sb/Applications" "$sb/Library/Audio/Plug-Ins/HAL/VoiceIsolator.driver"
  : > "$sb/calls.log"
  sed -e "s#/Applications#$sb/Applications#g" -e "s#/Library/Audio#$sb/Library/Audio#g" "$f" > "$sb/repo/scripts/install.sh"
  /bin/cp "$ROOT/scripts/raycast-guard.sh" "$sb/repo/scripts/"
  /bin/cp "$ROOT/VERSION" "$sb/repo/VERSION"
  chmod +x "$sb/repo/scripts/install.sh"
  for c in sudo rm cp osascript killall open sleep; do
    printf '#!/bin/bash\necho "%s $*" >> "%s"\n' "$c" "$sb/calls.log" > "$sb/bin/$c"
    chmod +x "$sb/bin/$c"
  done
  printf '#!/bin/bash\necho "pgrep $*" >> "%s"\n[[ -f "%s/running" ]]\n' "$sb/calls.log" "$sb" > "$sb/bin/pgrep"
  chmod +x "$sb/bin/pgrep"
  # A stale build already in build/ (the old version): it must never be what gets installed.
  mkdir -p "$sb/repo/build/Solo.app/Contents/MacOS" "$sb/repo/build/driver/VoiceIsolator.driver"
  printf '#!/bin/bash\n# --raycast-dictating\nexit 0\n' > "$sb/repo/build/Solo.app/Contents/MacOS/VoiceIsolator"
  chmod +x "$sb/repo/build/Solo.app/Contents/MacOS/VoiceIsolator"
  /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string 0.0.1" "$sb/repo/build/Solo.app/Contents/Info.plist" >/dev/null
  # The fake build: logs itself, then sets the built app's version (or fails).
  if [[ "$ver" == FAIL ]]; then
    printf '#!/bin/bash\necho "build.sh" >> "%s"\nexit 1\n' "$sb/calls.log" > "$sb/repo/scripts/build.sh"
  else
    printf '#!/bin/bash\necho "build.sh" >> "%s"\n/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString %s" build/Solo.app/Contents/Info.plist\n' \
      "$sb/calls.log" "$ver" > "$sb/repo/scripts/build.sh"
  fi
  chmod +x "$sb/repo/scripts/build.sh"
  [[ "$name" == stuck* ]] && touch "$sb/running"
  OUT=$( cd "$sb/repo" && PATH="$sb/bin:$PATH" ./scripts/install.sh "$@" 2>&1 ); CODE=$?
  CALLS=$(cat "$sb/calls.log")
}
# changes: the logged calls that would change something (everything but the build and pgrep).
changes() { printf '%s\n' "$CALLS" | grep -vE '^(build\.sh|pgrep |sudo -v|sleep )' | grep -c .; }
VER=$(tr -d '[:space:]' < "$ROOT/VERSION")
for args in "" "--app-only"; do
  run_install "fresh${args}" "$VER" $args
  check '[[ $CODE -eq 0 ]]' "install.sh $args with a stale build: exit $CODE ($OUT)"
  check '[[ "$(printf "%s\n" "$CALLS" | head -1)" == build.sh ]]' "install.sh $args rebuilds first even with a build already there (calls: $(echo $CALLS))"
  check 'printf "%s\n" "$CALLS" | grep -q "^open "' "install.sh $args installs once the build matches"
  run_install "mismatch${args}" "0.0.2" $args
  check '[[ $CODE -ne 0 && "$OUT" == *"doesn'"'"'t match VERSION"* && "$OUT" == *"Nothing was changed."* ]]' \
    "install.sh $args refuses a build whose version isn't VERSION (got $CODE: $OUT)"
  check '[[ $(changes) -eq 0 ]]' "install.sh $args changed something with the wrong version built: $(echo $CALLS)"
  run_install "buildfail${args}" FAIL $args
  check '[[ $CODE -ne 0 && "$OUT" == *"Nothing was changed."* && $(changes) -eq 0 ]]' \
    "install.sh $args refuses when the build fails, changing nothing (got $CODE: $OUT; calls: $(echo $CALLS))"
done
run_install "stuck-app-only" "$VER" --app-only
check '[[ $CODE -ne 0 && "$OUT" == *"Solo was asked to quit but is still running; nothing was replaced."* ]]' \
  "--app-only with the old app still running says so (got $CODE: $OUT)"
check '! printf "%s\n" "$CALLS" | grep -qE "^(rm|cp|open) "' "--app-only with the old app still running replaced something: $(echo $CALLS)"

# The release zip carries the guard beside the scripts that source it.
check 'grep -q "scripts/raycast-guard.sh" "$ROOT/.github/workflows/release.yml"' "release.yml packages raycast-guard.sh"

if [[ $fail -ne 0 ]]; then
  echo "raycast_guard_test: failures above"
  exit 1
fi
echo "raycast_guard_test: all passed"
