# Shared helpers for the scripts in ios/Tools. Source it, don't run it.
# Written for the bash 3.2 that ships with macOS.

# The one iPhone simulator every script and session uses (iPhone 18 Pro),
# and the Apple Watch simulator paired with it. Override with env vars.
IWALK_SIM="${IWALK_SIM:-CF4E73E3-A032-4DDF-BEDA-6E0846354EEF}"
IWALK_WATCH_SIM="${IWALK_WATCH_SIM:-6B9D700B-2BA0-4FC5-896E-3F345E509873}"

IWALK_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
IWALK_IOS="$IWALK_ROOT/ios"
IWALK_DERIVED="$IWALK_ROOT/build/DerivedData"
IWALK_PACKAGES="$HOME/Library/Caches/iWalk-SourcePackages"

# macOS has no timeout(1). Run "$@" and kill it after $1 seconds.
# Returns the command's status; a killed command returns 143 or 137.
run_with_timeout() {
  local secs=$1
  shift
  "$@" &
  local pid=$!
  (
    trap 'exit 0' TERM
    i=0
    while [ "$i" -lt "$secs" ]; do
      sleep 1
      kill -0 "$pid" 2>/dev/null || exit 0
      i=$((i + 1))
    done
    echo "Timed out after ${secs}s: $*" >&2
    kill -TERM "$pid" 2>/dev/null
    sleep 2
    kill -KILL "$pid" 2>/dev/null
  ) &
  local watcher=$!
  local status=0
  wait "$pid" || status=$?
  kill "$watcher" 2>/dev/null || true
  wait "$watcher" 2>/dev/null || true
  return "$status"
}

# Print the UDIDs of every booted simulator, one per line.
booted_udids() {
  xcrun simctl list devices booted |
    grep -oE '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}' || true
}
