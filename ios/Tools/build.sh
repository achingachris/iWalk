#!/usr/bin/env bash
# Build iWalk into the one shared DerivedData so builds stay incremental.
# Never pass your own -derivedDataPath: a fresh one means a cold 20-60 s build
# (and a fresh package checkout) instead of a few seconds.
#
# Usage: ios/Tools/build.sh [sim|device|watchsim] [extra xcodebuild args...]
#   sim       iWalk for the iPhone 18 Pro simulator (default). Includes
#             iWalkWidgets and the embedded Watch app (iWalk.app/Watch).
#   device    iWalk for a physical iPhone, Watch app embedded. Uses
#             IWALK_DEVICE (UDID) if set, else generic/platform=iOS.
#   watchsim  only the iWalkWatch scheme, for the Watch simulator. Use it for
#             Watch-only changes; never for the physical Watch.
#
# Prints errors, warnings and the result; the full log is in build/last-build.log.
# Exits with xcodebuild's status.
set -euo pipefail
# shellcheck source=ios/Tools/lib.sh
source "$(dirname "$0")/lib.sh"

preset="${1:-sim}"
if [ $# -gt 0 ]; then shift; fi

extra=()
case "$preset" in
  sim)
    scheme=iWalk
    destination="platform=iOS Simulator,id=$IWALK_SIM"
    products=Debug-iphonesimulator/iWalk.app
    ;;
  device)
    scheme=iWalk
    if [ -n "${IWALK_DEVICE:-}" ]; then
      destination="platform=iOS,id=$IWALK_DEVICE"
    else
      destination="generic/platform=iOS"
    fi
    products=Debug-iphoneos/iWalk.app
    extra=(-allowProvisioningUpdates)
    ;;
  watchsim)
    scheme=iWalkWatch
    destination="platform=watchOS Simulator,id=$IWALK_WATCH_SIM"
    products=Debug-watchsimulator/iWalkWatch.app
    ;;
  *)
    sed -n '2,16p' "$0"
    exit 2
    ;;
esac

# Regenerate the project only when project.yml changed or files were added or
# removed (a directory's mtime changes then). --use-cache makes a false alarm
# cheap: xcodegen leaves the project alone if the spec and file list match.
pbxproj="$IWALK_IOS/iWalk.xcodeproj/project.pbxproj"
if [ ! -f "$pbxproj" ] ||
  [ "$IWALK_IOS/project.yml" -nt "$pbxproj" ] ||
  [ -n "$(find "$IWALK_IOS/iWalk" "$IWALK_IOS/iWalkWatch" "$IWALK_IOS/iWalkWidgets" \
    -type d -newer "$pbxproj" -print -quit)" ]; then
  echo "Regenerating iWalk.xcodeproj"
  (cd "$IWALK_IOS" && xcodegen generate --use-cache --quiet)
fi

mkdir -p "$IWALK_ROOT/build"
log="$IWALK_ROOT/build/last-build.log"
start=$(date +%s)

set +e
xcodebuild \
  -project "$IWALK_IOS/iWalk.xcodeproj" \
  -scheme "$scheme" \
  -configuration Debug \
  -destination "$destination" \
  -derivedDataPath "$IWALK_DERIVED" \
  -clonedSourcePackagesDirPath "$IWALK_PACKAGES" \
  ${extra[@]+"${extra[@]}"} \
  "$@" \
  build 2>&1 |
  tee "$log" |
  grep -E --line-buffered '(error|warning): |\*\* BUILD '
status=${PIPESTATUS[0]}
set -e

elapsed=$(($(date +%s) - start))
if [ "$status" -eq 0 ]; then
  echo "Built $scheme ($preset) in ${elapsed}s: $IWALK_DERIVED/Build/Products/$products"
else
  echo "Build failed ($preset, ${elapsed}s, status $status). Full log: $log" >&2
fi
exit "$status"
