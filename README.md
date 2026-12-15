<img src="docs/screenshots/icon.png" width="96" alt="iWalk app icon">

# iWalk

Plan a walk, hike or run on your iPhone while online, then follow it, record it and sync it with **no internet**, on the iPhone, the Apple Watch, or both. Workouts are saved to Apple Health and appear in Fitness with their route map. Route planning uses a self-hosted [Valhalla](https://github.com/valhalla/valhalla) server built from OpenStreetMap data for Kenya.

**Status:** prototype, built and field-tested in Mombasa with a free Apple developer account.

## Screenshots

Demo routes around Fort Jesus, Old Town and Mama Ngina Drive in Mombasa.

**Plan while online**

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/plan.png" width="240" alt="Planning a 1.93 km walking loop through Old Town with distance, time, climb and an elevation chart"><br><sub>Plan a walk, hike or run</sub></td>
    <td align="center"><img src="docs/screenshots/saved-routes-map.png" width="240" alt="Two saved routes drawn as dashed purple lines on a map of Mombasa"><br><sub>Saved routes on the map</sub></td>
    <td align="center"><img src="docs/screenshots/route-detail.png" width="240" alt="Route details with elevation profile and Start on Apple Watch and Start on iPhone buttons"><br><sub>Start on Apple Watch or iPhone</sub></td>
  </tr>
</table>

**Follow it offline**

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/live-walk.png" width="240" alt="Live walk with the planned route in grey and the walked track in orange, distance, pace and remaining distance"><br><sub>Live tracking</sub></td>
    <td align="center"><img src="docs/screenshots/live-activity.png" width="240" alt="Lock screen Live Activity showing an off-route warning, distance, pace and distance left"><br><sub>Live Activity with off-route alert</sub></td>
    <td align="center"><img src="docs/screenshots/route-review.png" width="240" alt="After a run that took a different path: the saved route and walked path with Update, Save as new route and Keep original"><br><sub>Took a different path? Update the route</sub></td>
  </tr>
</table>

**Apple Watch**

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/watch-routes.png" width="200" alt="Watch app listing two synced routes"><br><sub>Synced routes</sub></td>
    <td align="center"><img src="docs/screenshots/watch-workout.png" width="200" alt="Watch workout with time, distance, heart rate and distance left"><br><sub>Workout with heart rate</sub></td>
    <td align="center"><img src="docs/screenshots/watch-route.png" width="200" alt="Watch route view with the planned route, walked track and current position, no map tiles needed"><br><sub>Route view, no map tiles needed</sub></td>
  </tr>
</table>

## Features

- **Plan routes on a map** with walk, hike or run costing, distance, time and an elevation profile. Saved routes are shown on the map.
- **Follow routes offline** on iPhone or Apple Watch, with live stats, off-route alerts, a Live Activity on the lock screen, and a plain route view when map tiles aren't available.
- **Start on Apple Watch from the iPhone.** The Watch records the workout (with heart rate) and the phone shows it live. You can also start a walk without a route on either device.
- **Phone ↔ Watch sync** over Bluetooth or local Wi-Fi: routes go to the Watch, finished walks come back to the phone.
- **Routes learn from your walks.** If you walked a different path, iWalk offers to update the saved route. A walk without a plan is saved as a new route once you're online.

## Requirements

- A Mac with Xcode 27 and [Homebrew](https://brew.sh)
- To run on devices: an iPhone on iOS 18 or later, optionally an Apple Watch on watchOS 11 or later, and a free Apple ID (Personal Team) signed in to Xcode
- For route planning in Mombasa: a VPS for the routing server (Ubuntu 24.04, 2 vCPU, 4 GB RAM, 40 GB disk, ports 80 and 443 open)

## Run it in the Simulator

No server, Apple ID or config file is needed for a first look. Without a server, iWalk plans with Apple Maps walking directions, which only work where Apple has walking coverage (not in Mombasa).

1. Clone the repository:
   ```bash
   git clone https://github.com/achingachris/iWalk.git && cd iWalk
   ```
2. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from `ios/project.yml` and is git-ignored:
   ```bash
   brew install xcodegen
   ```
3. Generate the project and open it:
   ```bash
   cd ios && xcodegen generate && open iWalk.xcodeproj
   ```
4. Pick the `iWalk` scheme and an iPhone simulator, then press **⌘R**. To try the Watch app on its own, pick the `iWalkWatch` scheme and an Apple Watch simulator.

To build from the command line instead, from `ios/`:

```bash
xcodebuild -project iWalk.xcodeproj -scheme iWalk -destination 'platform=iOS Simulator,name=iPhone 17' build
```

Run `xcodegen generate` again after every pull and after adding or removing files.

## Run it on your iPhone and Apple Watch

1. Deploy the routing server on your VPS by following [docs/deploy-server.md](docs/deploy-server.md). At the end you get a base URL and an API key. You can skip this and plan with Apple Maps instead, as in the Simulator.
2. Create your local config from `ios/`. It is git-ignored, so the key never gets committed:
   ```bash
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```
   Then set these values in `ios/Config/Local.xcconfig`:
   - `DEVELOPMENT_TEAM`: your Personal Team ID, from **Xcode → Settings → Accounts**.
   - `BUNDLE_PREFIX`, such as `com.yourname`: pick one and never change it. Free accounts get 10 App IDs per 7 days.
   - `IWALK_BASE_URL`: write it as `https:/$()/your-host`, because `//` starts a comment in xcconfig. Leave it empty to use Apple Maps.
   - `IWALK_API_KEY`: the key from your server.
3. Regenerate the project so it picks up the new values:
   ```bash
   xcodegen generate && open iWalk.xcodeproj
   ```
4. In Xcode, sign in under **Settings → Accounts**. Pair your iPhone and Apple Watch in **Device Hub** (**Xcode → Open Developer Tool → Device Hub**).
5. Run the `iWalk` scheme on the iPhone. Xcode installs the Watch app with it.
6. On first launch, trust your developer profile on the iPhone: **Settings → General → VPN & Device Management**. Then allow Location and Health access when iWalk asks.

Apps installed with a free Apple ID stop opening after **7 days**. Run them from Xcode again to renew; your routes and history are kept.

## Usage

- **Plan:** tap the map to add points, drag a point to move it, or long-press it and choose **Delete point**. Pick Walk, Hike or Run, then tap **Save**. Planning needs internet.
- **Routes:** open a saved route and tap **Start on Apple Watch** or **Start on iPhone**. Or tap **▶** to start a walk, hike or run without a route.
- **History:** your walks, other walking, hiking and running workouts from Health, and route suggestions after walks that took a different path.
- **Sync:** phone ↔ Watch connection status, route versions and pending transfers.

## Project layout

| Path | What it is |
|---|---|
| `ios/` | iPhone app, Watch app, Live Activity widget and the shared `iWalkCore` Swift package. See [ios/README.md](ios/README.md) |
| `server/` | Valhalla behind Caddy (HTTPS and a shared-key check), deployed with Docker Compose. See [server/README.md](server/README.md) |
| `docs/` | [Deployment guide](docs/deploy-server.md), [field-test checklist](docs/field-test.md) and a sample route response |
