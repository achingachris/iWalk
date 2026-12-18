<img src="docs/screenshots/icon.png" width="96" alt="iWalk app icon">

# iWalk

Plan a walk, hike or run on your iPhone while online, then follow it, record it and sync it with **no internet**, on the iPhone, the Apple Watch, or both. Workouts are saved to Apple Health and appear in Fitness with their route map. Route planning uses a self-hosted [Valhalla](https://github.com/valhalla/valhalla) server built from OpenStreetMap data for Kenya.

**Status:** prototype, built and field-tested in Mombasa with a free Apple developer account.

## Screenshots

Demo routes around Fort Jesus, Old Town and Mama Ngina Drive in Mombasa.

**Plan while online**

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/plan.png" width="240" alt="Planning a 1.46 km walking loop on a satellite map, with distance, time, climb, an elevation chart and weather"><br><sub>Plan a walk, hike or run</sub></td>
    <td align="center"><img src="docs/screenshots/saved-routes-map.png" width="240" alt="Saved routes drawn on a satellite map of Mombasa, with the floating tab bar open"><br><sub>Saved routes on the map</sub></td>
    <td align="center"><img src="docs/screenshots/route-detail.png" width="240" alt="Mama Ngina Drive Run route page with map, distance, time, climb, elevation profile and the current weather"><br><sub>Route details and weather</sub></td>
  </tr>
</table>

**Follow it, even offline**

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/live-walk.png" width="240" alt="Live run at 38% done, with 2.01 km left, an estimated finish time, a progress ring and a bar along the route; the map colours the part already run"><br><sub>Live progress</sub></td>
    <td align="center"><img src="docs/screenshots/live-terrain.png" width="240" alt="Live Terrain page with the route elevation filled up to the current spot and 17 m of climb left"><br><sub>Climb still ahead</sub></td>
    <td align="center"><img src="docs/screenshots/live-activity.png" width="240" alt="Lock Screen Live Activity at 34% done with a progress bar, km left, distance, pace and finish time"><br><sub>Lock Screen progress</sub></td>
  </tr>
</table>

**Plan ahead and look back**

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/planned.png" width="240" alt="Planned tab with the next run counting down to Wednesday 07:00 and its forecast"><br><sub>Planned walks with a countdown</sub></td>
    <td align="center"><img src="docs/screenshots/history.png" width="240" alt="History list of walks with source, weather, favourites and a prompt to review a different path"><br><sub>History</sub></td>
    <td align="center"><img src="docs/screenshots/walk-detail.png" width="240" alt="A finished run with the saved route and the path walked, stats, the weather at the time and moments"><br><sub>Walk details, weather and moments</sub></td>
  </tr>
</table>

**Stats**

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/stats.png" width="240" alt="Stats for the year: distance, time, walks, calories and pace tiles, and monthly distance bars coloured by change"><br><sub>Totals and trends</sub></td>
    <td align="center"><img src="docs/screenshots/stats-habits.png" width="240" alt="Records and a weekday by time-of-day grid on a colour scale, with the insight that most walks are on Thursday mornings"><br><sub>Records and habits</sub></td>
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
- **Live progress** with % done, km left, an estimated finish, the climb still ahead, pace by minute and km splits, and the same progress bar on the Lock Screen and Dynamic Island.
- **Weather and planned walks.** Forecasts from Open-Meteo show the best times to go. Schedule a walk in iWalk with a countdown and a reminder, or add it to Calendar or Reminders.
- **History and stats.** Favourite walks, add photos, videos, voice notes and notes, share a walk as an image, and see totals, trends, records and walking habits.
- **Routes learn from your walks.** If you walked a different path, iWalk offers to update the saved route. A walk without a plan is saved as a new route once you're online.
- **Walk with Spotify.** Pick a playlist for a route and it starts with the walk, on the iPhone or the Watch. The live screen shows what's playing, with play/pause and skip, and each finished walk gets its songs and a **Music Mood**. The mood comes from Apple's on-device model on iOS 26, or from the artists' genres on earlier versions.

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
   - `SPOTIFY_CLIENT_ID` (optional): the Client ID of an app you create in the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard). Tick **Web API**, add the Redirect URI `iwalk-spotify://callback`, and add your Spotify account under **User Management**. Leave it empty to hide the music features. The app owner needs Spotify Premium, and only Premium accounts can start music from iWalk.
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
