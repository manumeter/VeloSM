# VeloSM

Bicycle touring navigation based on OpenStreetMap, built for **long multi-day tours**
(hundreds to thousands of kilometers). Flutter app for Android; the same code base
builds for iOS.

## Features

- **Plan multi-day tours** on the map: search places or long-press to add waypoints.
  Routing uses [BRouter](https://brouter.de) with the touring profile and prefers signposted
  cycle routes: *Long routes* (default) stays on regional, national and EuroVelo routes for as
  long as possible, even if that takes longer; *Any route* counts local ones the same and is
  shorter, but changes often. Other profiles: safety, road bike, gravel, shortest.
- **Change the order** of destinations by dragging them; only the ways that change are
  recalculated.
- **Follow signposted routes**: search EuroVelo, national, regional and local cycle
  routes (via [Waymarked Trails](https://cycling.waymarkedtrails.org)) and import one
  as a tour. Super-routes like EuroVelo 6 are assembled into one line: VeloSM picks one
  path through parallel alternatives (e.g. both Danube banks), drops stray mapping
  fragments, and turns unmapped gaps into legs that are routed automatically.
- **Long legs**: public routing servers abort long searches. VeloSM retries, uses BRouter's
  quick approximate search and, for very long legs, routes step by step. Start, destination
  and a few places in between are enough, even for 2000 km.
- **Signposted routes you follow**: the *Routes* tab lists every section of the tour with the
  symbol of the route it follows, including the stretches without signs.
- **Nights** divide the tour into days. *Plan nights* lists campsites, hostels, hotels or
  shelters with distance and climb from the previous night and from your position. Pick one, and
  the list continues from there. The route then leads via the place; removing the night restores
  it, and choosing another place moves it. Nights stand between the days in the plan and have
  their own, larger markers on the map. *Own place* puts a night anywhere on the map, for
  private accommodation or wild camping.
- **Day stops** are what you need while riding: look for one kind at a time (water, toilets, food,
  bike shops, ...), with distance, climb and detour. Tapping a place calculates the exact detour.
  Results are **stored on the device**, so they work offline. Shelters are both.
- **Navigation**: the map follows the position and turns with the riding direction (optional).
  Shows turns, the signposted route being followed, for how long, and which one comes next.
  One tap opens the elevation profile (next 10 km, day or tour) with your position and the climb
  left.
  Tonight's place is always shown with distance and climb; day stops are listed up to there,
  including the last one before it. Leaving the route changes nothing until you tap *Reroute*; the way ridden meanwhile becomes
  part of the tour, so it ends up as the route you really took. *Simulate ride* works without GPS.
- **GPX import/export**: each track in a GPX file becomes one day; export writes one
  track per day plus overnight stops and (optionally) the downloaded places.
- Map styles: CyclOSM, OpenStreetMap, OpenTopoMap, or a custom tile URL (e.g.
  Thunderforest OpenCycleMap with your API key), plus a signposted-routes overlay.

## Development

```bash
flutter pub get
flutter analyze
flutter test                                  # unit + widget tests (offline)
flutter test --run-skipped -t network         # checks against the live services
flutter run                                   # on a connected device / emulator
flutter build apk --release                   # Android
flutter build ipa                             # iOS (on macOS with Xcode)
```

### Code layout

| Path | Contents |
| --- | --- |
| `lib/core/` | Pure Dart logic: geo math, route matching + spatial index (`route_track.dart`), overnight stops and rerouting, signposted sections, GPX, compact polyline storage, assembly of route relations |
| `lib/models/` | Tour / waypoint / leg / stage, POI categories |
| `lib/services/` | BRouter, Overpass, Nominatim, Waymarked Trails clients; JSON file storage |
| `lib/state/` | App state, settings, tour editor (background routing), POI download/cache, navigation |
| `lib/ui/` | Screens and widgets |

A tour is a list of waypoints with one *leg* between each pair. Legs are either routed
(recalculated when waypoints move), imported tracks (kept as they are), or straight lines.
Overnight waypoints divide the tour into days. Tours are stored as JSON with
polyline-encoded geometry (a 4,000 km tour is about 300 KB).

## Releasing on iOS

No code changes are needed; the platform setup is already in place:

- `ios/Runner/Info.plist` has the location usage strings and the `location` background
  mode (navigation keeps tracking with the screen off).
- Set the bundle id / team in Xcode (`ios/Runner.xcworkspace`), then `flutter build ipa`.

On Android, the app uses a foreground service notification while navigating
(`FOREGROUND_SERVICE_LOCATION`). Before publishing, set up a release signing key in
`android/app/build.gradle.kts`; it currently signs release builds with the debug key.

## Services and usage policies

VeloSM uses free community services by default. Before a public release, read their
policies and consider your own instances. All of these can be changed in Settings:

- **Map tiles**: the OSM, CyclOSM and OpenTopoMap tile servers allow light interactive
  use only. Bulk/offline prefetching is **not** allowed, so the app only caches tiles
  you have viewed. For a large user base, use a commercial or self-hosted tile provider
  (custom tile URL setting).
- **BRouter** (`brouter.de`): public instance; self-hosting is easy (BRouter server +
  rd5 segment files). The server URL is configurable.
- **OSRM** (`routing.openstreetmap.de`, FOSSGIS): rough route showing the way on very long
  legs, only when BRouter can't route them at once.
- **Overpass API**: list of servers is configurable; requests are batched (about 120 km
  of route per request) and results are cached per tour.
- **Nominatim**: used only for explicit searches (no search-as-you-type), as its
  policy requires.
- **Waymarked Trails**: used for route search and import, and to find the signposted routes a
  tour follows (two small requests per 15 km, stored with the tour) and their symbols.

Map data © OpenStreetMap contributors (ODbL).

The app icon is `design/icons/11-night-ride*.svg`; its two colors are also those of the app
(`lib/ui/theme.dart`). The other files there are earlier proposals.
