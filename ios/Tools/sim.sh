#!/usr/bin/env bash
# Keep exactly one iPhone simulator running (plus its paired Watch only for
# Watch work). Every extra booted simulator slows builds and can wedge
# CoreSimulatorService for everyone.
#
# Usage:
#   ios/Tools/sim.sh up          shut down other simulators, boot the iPhone
#   ios/Tools/sim.sh up watch    same, and also boot the paired Watch
#   ios/Tools/sim.sh down        shut down the Watch simulator
#   ios/Tools/sim.sh down all    shut down every simulator
#   ios/Tools/sim.sh booted      list booted simulators
#   ios/Tools/sim.sh reset       simctl hung: restart CoreSimulatorService once,
#                                then boot the iPhone again
set -euo pipefail
# shellcheck source=ios/Tools/lib.sh
source "$(dirname "$0")/lib.sh"

SIMCTL_TIMEOUT="${SIMCTL_TIMEOUT:-30}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-120}"

simctl() {
  if ! run_with_timeout "$SIMCTL_TIMEOUT" xcrun simctl "$@"; then
    echo "simctl $1 failed or hung. Run '$0 reset' once; do not boot another simulator." >&2
    return 1
  fi
}

boot() {
  local udid=$1
  if booted_udids | grep -qx "$udid"; then
    return 0
  fi
  simctl boot "$udid"
  # bootstatus without -b: wait for this device only, never boot anything else.
  if ! run_with_timeout "$BOOT_TIMEOUT" xcrun simctl bootstatus "$udid" >/dev/null; then
    echo "$udid did not finish booting. Run '$0 reset' once; do not boot another simulator." >&2
    return 1
  fi
}

# Shut down every booted simulator not named in the arguments.
shutdown_others() {
  local udid keep
  for udid in $(booted_udids); do
    keep=no
    for allowed in "$@"; do
      [ "$udid" = "$allowed" ] && keep=yes
    done
    if [ "$keep" = no ]; then
      echo "Shutting down extra simulator $udid"
      simctl shutdown "$udid"
    fi
  done
}

cmd="${1:-booted}"
arg="${2:-}"

case "$cmd" in
  up)
    if [ "$arg" = watch ]; then
      shutdown_others "$IWALK_SIM" "$IWALK_WATCH_SIM"
      boot "$IWALK_SIM"
      boot "$IWALK_WATCH_SIM"
    else
      shutdown_others "$IWALK_SIM"
      boot "$IWALK_SIM"
    fi
    xcrun simctl list devices booted
    ;;
  down)
    if [ "$arg" = all ]; then
      simctl shutdown all
    elif booted_udids | grep -qx "$IWALK_WATCH_SIM"; then
      simctl shutdown "$IWALK_WATCH_SIM"
    fi
    ;;
  booted)
    xcrun simctl list devices booted
    ;;
  reset)
    # This shuts down every simulator, which is the point.
    killall -9 com.apple.CoreSimulator.CoreSimulatorService 2>/dev/null || true
    boot "$IWALK_SIM"
    xcrun simctl list devices booted
    ;;
  *)
    sed -n '2,15p' "$0"
    exit 2
    ;;
esac
