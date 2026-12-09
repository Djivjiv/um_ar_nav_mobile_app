# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

UM-AR Nav: a Flutter (Dart SDK ^3.12) campus navigation app for the University of Mindanao Matina Campus, with a 2D map, indoor floor-plan routing and AR guidance. Targets Android and iOS, with an existing Supabase backend. The README is the source of truth for setup, session and feedback rules, and the pre-phone-test checklist.

## Commands

```bash
flutter pub get
flutter analyze                       # lints: package:flutter_lints, platform dirs excluded
flutter test                          # all tests in test/
flutter test test/shared_dijkstra_test.dart  # single file (use any file in test/)
flutter test --plain-name "some test name"   # single test by name
```

Running or building needs three `--dart-define`s: `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `MAPTILER_KEY` (iOS Google sign-in also needs `GOOGLE_IOS_CLIENT_ID`). The easiest way is `--dart-define-from-file=dart_defines.json`, a file git ignores:

```bash
flutter run --release --dart-define-from-file=dart_defines.json
flutter build apk --release --dart-define-from-file=dart_defines.json
```

If a key is missing, `main.dart` runs `SetupRequiredApp` instead of the app (see `lib/core/config/required_keys.dart`). Don't commit key values.

## Architecture

Layered as `lib/core` → `lib/data` → `lib/domain` → `lib/presentation`.

- **Wiring (`lib/main.dart`)**: it creates one instance of each repository and hands them to `OfflineSync` (`lib/data/offline_sync.dart`). Those same instances are then given to `MultiRepositoryProvider`, so background sync and the screens share the same in-memory caches. When adding a repository that needs offline data, register it in both places.
- **Offline first**: repositories read through `lib/data/local/offline_cache.dart`. Writes such as SUS answers and comments go through `pending_write_queue.dart` and are flushed when the connection returns (`core/network/connectivity_service.dart`). Map tiles and floor-plan images are cached on disk (`campus_tile_cache.dart`, `floor_plan_image_cache.dart`). Offline, the map stops zooming out at level 16.
- **State**: `flutter_bloc` cubits in `lib/presentation/bloc/`: auth, building, search, outdoor_nav and indoor_nav. `AuthState` holds the role and visitor rules. For example, `canSeeIndoorMap` hides the 2D indoor map from visitors, who get written steps from `domain/services/indoor_text_steps.dart` instead.
- **Routing**: `go_router` in `lib/presentation/routes/app_router.dart`, with an auth/visitor redirect guard. `AccountAccessWatcher` and `VisitorExpiryWatcher` wrap the app and enforce account status and session expiry: 8 hours for users, 2 hours for visitors (`AppConfig`). Visitor time comes from the server clock (`core/utils/server_clock.dart`), not the device clock.
- **Pathfinding**: `DijkstraService.search` (`lib/domain/services/dijkstra_service.dart`) is the app's only Dijkstra. Outdoor, indoor, multi-phase (outdoor→indoor, `core/utils/navigation_phase_manager.dart`) and indoor AR routes all use it. Don't add a second one. `InstructionService` turns bearings into turn-by-turn text, and `off_route_tracker.dart` handles rerouting.
- **Map**: `flutter_map` v8 with MapTiler tiles (`presentation/widgets/um_map_widget.dart`, `campus_tile_provider.dart`).

### AR / Unity integration

- **AR is indoor only.** GPS-based outdoor AR was removed (tag `before-outdoor-ar-removal` marks the last commit before that work): no AR button on outdoor routes, no camera/compass AR screen, no AR path network (`OutdoorArRepository`, `ar_network_routing.dart`), no debug "AR test route", and no outdoor `route` message. Don't bring any of it back without being asked; `test/unity_bridge_contract_test.dart` fails if `lib/` sends `route` again.
- AR runs as a Unity player that is exported as an Android library into `android/unityLibrary/` and launched as its own Activity. It does not use `flutter_unity_widget`, whose Gradle setup can't build under this project's Android Gradle Plugin.
- `android/settings.gradle.kts`, `android/build.gradle.kts` and `android/app/build.gradle.kts` include `:unityLibrary` only if `android/unityLibrary/build.gradle(.kts)` exists. Without it the app still builds.
- The bridge is `android/app/src/main/kotlin/com/example/um_ar_mobile_app/UnityBridge.kt`. It uses MethodChannel `com.um.arnav/unity` and EventChannel `com.um.arnav/unity_events`, and refers to Unity classes only by reflection. Keep the proguard keep rule for `UnityBridge.onUnityMessage`.
- The JSON message contract is in `lib/domain/models/ar_messages.dart`:
  - Flutter → Unity, sent to the `FlutterBridge.OnFlutterMessage` game object: `indoor_route`, `clear`, `realign`. The outdoor `route` message is gone.
  - `indoor_route`: `building`, `floor` and `metersPerPixel` (start floor), `floorScaleCalibrated`, `destinationName`, `arriveRadiusMeters` (3.0, `ArNavConfig.indoorArrivalRadiusMeters`), `nodes`. Each node: `id`, `x`/`y` (floor-plan pixels), `xm`/`ym` (metres in one shared route frame, chained by `chainRouteMetres`: a measured edge's `real_length_m` or else pixels × that floor's scale, with each later floor starting at the previous floor's stair node), `floor`, `label`, `stairGroup`.
  - Unity → Flutter: `ready`, `status`, `arrived`, `qr_scanned`, `exit`, plus `error` from the bridge.
- **Unity is hidden, never destroyed.** Unity's Exit button / Back key sends `exit`; `UnityBridge.hideUnity` brings Flutter's task to the front (`ActivityManager.appTasks` + `moveToFront()`), and so do `stopNavigation` (clear, then hide) and leaving or arriving on `unity_ar_screen.dart`. Nothing calls `finish()` or `Application.Quit`. Reopening (`startIndoorNavigation` again) returns through onNewIntent with no new `ready`, so Flutter sends `clear` then `indoor_route` at once; a player still alive when the screen opens (`isUnityRunning`) is treated as ready.
- Change the Dart, Kotlin and Unity C# sides together. `UnityBridge.kt` still has an unused `startOutdoorNavigation` case; Dart only calls `startIndoorNavigation`.
- The AR tab (`ar_screen.dart`) picks a room or facility (its own search, `indoor_destination_picker.dart`, or the Map tab's route destination), then starts `unity_ar_screen.dart` by **Scan entrance QR** or **Choose my entrance** (linked entrances, `linkedEntrances`). Both go through `planEntranceIndoorRoute` in `unity_ar_route.dart` and the one `_acceptRoute` send. There is no fallback without Unity; the tab says Unity is missing.
- Indoor AR trips log to `navigation_sessions` (mode `ar`) from the first accepted route: `from_node` = entrance indoor node, `to_node` = room/facility id, `distance_meters` and `total_steps` from `indoorRouteStats` (`indoor_steps.dart`, the same step rule as the 2D indoor screen). Off-route events = Unity's remaining distance growing past `ArNavConfig.indoorOffRouteMeters` above the closest so far; a new entrance mid-trip is a reroute. The admin app reads these columns, so keep them filled.

### Backend

The Supabase schema pieces used by this app are in `supabase/*.sql`. They don't run automatically: they're run by hand in the Supabase SQL editor, in the order given in the README. Access control depends on RLS, because the anon key is public. Sign-in uses only a school Google account. Email-format → role rules are in `lib/core/config/email_role_config.dart`.

## Flags (`lib/core/config/app_config.dart`)

- `kDevCoordinateTools`: on in debug builds, off in release.
- `kBlockScreenCapture`: currently `false`. It's Android only and is kept off while thesis data is gathered.
- `_forceSkipGeofence`: currently `true`, so the campus geofence check is off in every build. Set it to `false` only for on-campus testing.

Don't flip these without being asked.
