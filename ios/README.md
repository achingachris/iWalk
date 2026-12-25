# iWalk iOS + watchOS

The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). `iWalk.xcodeproj` is git-ignored, so regenerate it after pulling or after adding files.

## Setup
1. Install XcodeGen once:
   ```bash
   brew install xcodegen
   ```
2. Create your local config (git-ignored), then set `DEVELOPMENT_TEAM`, `BUNDLE_PREFIX` and, once the server is up, `IWALK_BASE_URL` / `IWALK_API_KEY`:
   ```bash
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```
3. Generate and open:
   ```bash
   xcodegen generate && open iWalk.xcodeproj
   ```
4. Sign in to Xcode (**Settings → Accounts**), pair your iPhone and Apple Watch in **Device Hub** (**Xcode → Open Developer Tool → Device Hub**), then run the `iWalk` scheme on your iPhone. Xcode installs the Watch app with it.

Free-account notes: don't change `BUNDLE_PREFIX` once set (10 App IDs per 7 days), and re-run from Xcode every 7 days.

## Targets
| Target | What it is |
|---|---|
| `iWalk` | iOS app: planner, saved routes, live tracking, history, sync debug |
| `iWalkWidgets` | Live Activity (lock screen + Dynamic Island) |
| `iWalkWatch` | watchOS app: workouts with HealthKit, route view, sync |
| `iWalkCore` (package) | `iWalkCore`: models, Valhalla client, geometry, sync payloads. `iWalkStore`: SwiftData models |

## Command-line builds
```bash
xcodebuild -project iWalk.xcodeproj -scheme iWalk -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath ../build/DerivedData build
```

`Tools/build.sh [sim|device|watchsim]` does the same with one shared DerivedData and quiet output; `Tools/sim.sh` keeps a single simulator booted and `Tools/install-device.sh` installs the iPhone app and its embedded Watch app on your devices. They default to the maintainer's iPhone 18 Pro simulator; set `IWALK_SIM` (and `IWALK_WATCH_SIM`) to your own simulator UDIDs. See `../AGENTS.md`.

## Notes
- On iPhone, `HKLiveWorkoutBuilder` / `associatedWorkoutBuilder()` need iOS 26. iWalk targets iOS 18, so the Watch sends live stats to the phone itself (`MirrorUpdate` over `sendToRemoteWorkoutSession`). Phone-only workouts use a live `HKWorkoutSession` on iOS 26 and later, and `HKWorkoutBuilder` before that.
- Apple has no walking directions in Mombasa. The Apple fallback planner only helps where Apple has coverage; plan with the Valhalla server.
