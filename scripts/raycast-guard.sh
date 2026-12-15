# Guards shared by install.sh, install-release.sh and uninstall.sh (sourced, not run; the
# release zip carries this file beside them). Tested by Tests/raycast_guard_test.sh.
#
# Never cut off a dictation: restarting the audio system or quitting the app while Raycast
# dictates would lose his words. The app binary answers with the same rule its F18 tail-saver
# uses (Raycast's on-screen indicator): `VoiceIsolator --raycast-dictating` exits 0 not
# dictating, 3 dictating, anything else couldn't tell. Only 0 lets the script carry on; a crash,
# a kill, a hang (stopped after 10 s) or a binary without the check all refuse.

RAYCAST_GUARD_SECONDS=10

# Does this binary exist, run, and have the check? (Older builds don't.)
raycast_guard_usable() {
  [[ -f "$1" && -x "$1" ]] && LC_ALL=C grep -qaF -- "--raycast-dictating" "$1"
}

# Prints the first usable binary among the arguments; nothing (and status 1) when none is.
raycast_guard_first_usable() {
  local candidate
  for candidate in "$@"; do
    if raycast_guard_usable "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# Runs the check with a hard time limit. The check runs in its own process group, which is
# killed outright at the limit (so ignoring SIGALRM can't outlast it). Returns its exit code;
# 124 on time out, 128+n when killed by signal n.
raycast_guard_ask() {
  local code=0
  perl -e '
    my $limit = shift;
    my $pid = fork;
    defined $pid or exit 125;
    if ($pid == 0) { setpgrp(0, 0); exec @ARGV or exit 127; }
    $SIG{ALRM} = sub { kill "KILL", -$pid; kill "KILL", $pid; waitpid($pid, 0); exit 124; };
    alarm $limit;
    waitpid($pid, 0);
    my $status = $?;
    alarm 0;
    exit(($status & 127) ? 128 + ($status & 127) : $status >> 8);
  ' "$RAYCAST_GUARD_SECONDS" "$1" --raycast-dictating </dev/null >/dev/null 2>&1 || code=$?
  return "$code"
}

# raycast_guard <app binary> <what has happened so far, e.g. "Nothing was changed.">
# Returns when Raycast isn't dictating; otherwise says why, what has already been done, and
# exits the script with status 1.
raycast_guard() {
  local bin="$1" done_so_far="$2" code=0
  if ! raycast_guard_usable "$bin"; then
    echo "Can't check whether Raycast is dictating (no Solo app with the check found). $done_so_far" >&2
    echo "Build it with scripts/build.sh (or use a newer release), then run this again." >&2
    exit 1
  fi
  raycast_guard_ask "$bin" || code=$?
  case "$code" in
    0) return 0 ;;
    3) echo "Raycast is dictating. $done_so_far" >&2 ;;
    *) echo "Couldn't tell whether Raycast is dictating. $done_so_far" >&2 ;;
  esac
  echo "Run this again when Raycast finishes." >&2
  exit 1
}

# refuse_if_other_app <path to Solo.app>
# "Solo" is a common name: never replace or remove an app of that name that isn't this one
# (by bundle id, unchanged since Mac Voice Isolator). An unreadable bundle id counts as another
# app. Exits the script with status 1 before anything changes.
SOLO_BUNDLE_ID="agency.prompt-digital.VoiceIsolator"
refuse_if_other_app() {
  local app="$1" id=""
  [[ -e "$app" || -L "$app" ]] || return 0
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)" || id=""
  if [[ "$id" != "$SOLO_BUNDLE_ID" ]]; then
    echo "$app is another app; nothing was changed." >&2
    exit 1
  fi
}
