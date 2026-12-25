#!/usr/bin/env bash
# Build iWalk for the physical iPhone once and install it, then install the
# Watch app that is already embedded in that build. Never build the
# iWalkWatch scheme separately for the physical Watch.
#
# Usage: IWALK_DEVICE=<iPhone UDID> [IWALK_WATCH=<Watch UDID>] \
#          ios/Tools/install-device.sh [--launch] [--no-build]
#   Find the UDIDs with: xcrun devicectl list devices
#   --launch    launch the iPhone app after installing
#   --no-build  install the last device build as is
#
# The Watch is checked once. If it is locked, asleep or out of reach the script
# stops and says so; it does not retry. Unlock it and run the script again.
set -euo pipefail
# shellcheck source=ios/Tools/lib.sh
source "$(dirname "$0")/lib.sh"

: "${IWALK_DEVICE:?Set IWALK_DEVICE to the iPhone UDID (xcrun devicectl list devices)}"
INSTALL_TIMEOUT="${INSTALL_TIMEOUT:-180}"

launch=no
build=yes
for arg in "$@"; do
  case "$arg" in
    --launch) launch=yes ;;
    --no-build) build=no ;;
    *)
      sed -n '2,13p' "$0"
      exit 2
      ;;
  esac
done

if [ "$build" = yes ]; then
  "$(dirname "$0")/build.sh" device
fi

app="$IWALK_DERIVED/Build/Products/Debug-iphoneos/iWalk.app"
watch_app="$app/Watch/iWalkWatch.app"
[ -d "$app" ] || {
  echo "No device build at $app" >&2
  exit 1
}

echo "Installing iWalk on the iPhone"
run_with_timeout "$INSTALL_TIMEOUT" \
  xcrun devicectl device install app --device "$IWALK_DEVICE" "$app"

if [ "$launch" = yes ]; then
  bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
  xcrun devicectl device process launch --device "$IWALK_DEVICE" "$bundle_id"
fi

if [ -z "${IWALK_WATCH:-}" ]; then
  echo "IWALK_WATCH not set; skipped the Watch app."
  exit 0
fi
[ -d "$watch_app" ] || {
  echo "No embedded Watch app at $watch_app" >&2
  exit 1
}

# One readiness check, one install attempt, no retry loop.
if ! run_with_timeout 30 xcrun devicectl device info details --device "$IWALK_WATCH" >/dev/null 2>&1; then
  echo "The Watch is not reachable. Ask the user to unlock it and keep it near the iPhone, then run:" >&2
  echo "  IWALK_DEVICE=$IWALK_DEVICE IWALK_WATCH=$IWALK_WATCH $0 --no-build" >&2
  exit 3
fi

echo "Installing iWalkWatch on the Watch"
if ! run_with_timeout "$INSTALL_TIMEOUT" \
  xcrun devicectl device install app --device "$IWALK_WATCH" "$watch_app"; then
  echo "Watch install failed (usually locked or asleep). Ask the user to unlock it, then run:" >&2
  echo "  IWALK_DEVICE=$IWALK_DEVICE IWALK_WATCH=$IWALK_WATCH $0 --no-build" >&2
  exit 3
fi
echo "Installed on the iPhone and the Watch."
