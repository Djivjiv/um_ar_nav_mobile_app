# UM-AR Nav

Flutter navigation app for the University of Mindanao Matina Campus.
Connects to an existing Supabase backend. Targets Android and iOS.

## Setup

```bash
flutter pub get
```

### Keys

No keys are kept in the source. Three values are passed at run/build time
with `--dart-define`:

| Define | Value |
| --- | --- |
| `SUPABASE_URL` | Project URL, e.g. `https://YOUR-PROJECT.supabase.co` |
| `SUPABASE_ANON_KEY` | Project anon key. It is public by design; its safety depends entirely on the database's RLS policies |
| `MAPTILER_KEY` | MapTiler API key |

If one is missing, the app opens on a "Setup required" screen that names it.

Run on a device, debug:

```bash
flutter run --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY --dart-define=MAPTILER_KEY=YOUR_MAPTILER_KEY
```

Run on a device, release:

```bash
flutter run --release --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY --dart-define=MAPTILER_KEY=YOUR_MAPTILER_KEY
```

Build an Android APK, debug:

```bash
flutter build apk --debug --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY --dart-define=MAPTILER_KEY=YOUR_MAPTILER_KEY
```

Build an Android APK, release:

```bash
flutter build apk --release --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY --dart-define=MAPTILER_KEY=YOUR_MAPTILER_KEY
```

Build an Android App Bundle, release:

```bash
flutter build appbundle --release --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY --dart-define=MAPTILER_KEY=YOUR_MAPTILER_KEY
```

Build for iOS, release (on a Mac; add
`--dart-define=GOOGLE_IOS_CLIENT_ID=YOUR_IOS_CLIENT_ID` for Google sign-in):

```bash
flutter build ipa --release --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY --dart-define=MAPTILER_KEY=YOUR_MAPTILER_KEY
```

To avoid typing them, put the values in `dart_defines.json`, which git
ignores, and replace the three defines with
`--dart-define-from-file=dart_defines.json`:

```json
{
  "SUPABASE_URL": "https://YOUR-PROJECT.supabase.co",
  "SUPABASE_ANON_KEY": "YOUR_ANON_KEY",
  "MAPTILER_KEY": "YOUR_MAPTILER_KEY"
}
```

### Assets

`assets/images/umlogo.png` is the University of Mindanao seal. Every logo
usage has an icon fallback if the asset fails to load.

## Architecture

- **State**: `flutter_bloc` cubits (`auth`, `building`, `search`,
  `outdoor_nav`, `indoor_nav`)
- **Routing**: `go_router` with an auth/visitor redirect guard
  (`lib/presentation/routes/app_router.dart`)
- **Data**: repositories over `supabase_flutter`
  (`lib/data/repositories/`), models in `lib/data/models/`
- **Pathfinding**: `DijkstraService.search` is the app's one Dijkstra, used
  by the outdoor, indoor, multi-phase and indoor AR routes; `InstructionService`
  turns bearings into turn-by-turn text. Both in `lib/domain/services/`
- **Map**: `flutter_map` v8 with cached MapTiler tiles
  (`lib/presentation/widgets/um_map_widget.dart`)

Session rules:

- Sign-in is by school Google account only. An email in the student format
  (`first initial.lastname.idnumber@umindanao.edu.ph`) becomes a verified
  student automatically. Any other school email picks a role and waits for
  an admin. The formats are in `lib/core/config/email_role_config.dart`.
- Pending, rejected and inactive accounts can't use the app and see a short
  explanation. This is checked at sign-in, on launch and on each return to
  the app.
- Signed-in users stay signed in across app restarts for 8 hours from
  sign-in (`user_profiles.session_start`, with a local fallback). After that
  the splash screen signs them out and shows the login screen.
- Visitor sessions last 2 hours and are restored on restart until they
  expire. The server starts and times them (`supabase/visitor_sessions.sql`
  must be run first, or "Continue as Visitor" fails while online). The app
  keeps the server's time and counts on from it, offline too, so changing the
  phone's clock can't extend a session. At expiry the visitor is signed out
  and can start a new session or log in.
- Visitors can't see the 2D indoor map: the indoor part of a route shows
  numbered written steps instead. The outdoor map and indoor AR are the same
  for everyone. `canSeeIndoorMap` in `auth_state.dart` is the rule.
- Visitor trips and SUS answers carry the install's `device_code`, and the
  database flags them with `is_visitor` (no `user_id`).

Feedback rules:

- The SUS is asked once per person: `user_id` when signed in, else
  `device_code`. The phone keeps a flag, so this works offline, and asks the
  server too (`supabase/sus_once_per_person.sql`), which also holds the unique
  rule.
- After the SUS, and on each later arrival, an optional comment card appears
  once per trip. Signed-in users also have one on the profile screen.
  Comments go to `feedback_comments` (`supabase/feedback_comments.sql`).
- SUS answers and comments wait in the write queue until they reach the
  server, so neither is lost to a bad connection.

## Indoor AR

AR is indoor only. GPS-based outdoor AR was removed: the AR button on
outdoor routes, the camera/compass AR screen, the AR path network and the
debug "AR test route" are gone, and the app no longer sends the outdoor
`route` message (lat/lng nodes) to Unity. The 2D map still does all outdoor
routing.

The AR tab:

1. **Destination:** search for a room or facility on the AR tab, or use the
   room or facility the Map tab's route ends at.
2. **Start:** either **Scan entrance QR** (Unity reads the code at the
   entrance) or **Choose my entrance** (a list of the building's entrances
   that are linked to the indoor map; no QR code needed). Both end in the
   same `indoor_route` message to Unity.
3. Unity's `arrived` ends the trip and opens the SUS / comment flow.

Entrance QR codes hold `UM_AR://{buildings.id}/entrance/{node id}`, where the
node is the entrance's indoor node or its paired outdoor node. The app checks
it against the destination building's indoor map before anything is sent.

The `indoor_route` message (`lib/domain/models/ar_messages.dart`):

- top level: `building`, `floor` (start floor), `metersPerPixel` (start
  floor), `floorScaleCalibrated`, `destinationName`, `arriveRadiusMeters`
  (3.0) and `nodes`;
- each node: `id`, `x` / `y` (floor-plan pixels), `xm` / `ym` (metres, with
  that node's own floor `meters_per_pixel`, or the 0.05 default on an
  uncalibrated floor), `floor`, `label` and `stairGroup`. A floor change is
  two consecutive nodes with different `floor`, both with the same
  `stairGroup`.

Indoor AR trips are logged in `navigation_sessions` like 2D trips (mode
`ar`), from the first accepted route: `from_node` is the start entrance's
indoor node, `to_node` the room or facility id, with the route's metres and
turn-by-turn steps (`total_steps`, counted as on the 2D indoor screen). The
end row has `duration_seconds`, `error_count`, `reroute_count` and
`off_route_tracked`. Indoors there is no GPS position on the route, so an
off-route event is Unity's remaining distance growing more than 4 m above
the closest the user has been (back on route within 2 m), and a reroute is a
new entrance replacing the route mid-trip. The thresholds are in
`ArNavConfig`.

## Updating the Unity export

After a new Unity "Export Project" build, refresh `android/unityLibrary`
with the script. Do not copy the files by hand:

```powershell
android\gradlew --stop   # release file locks in unityLibrary\build and .cxx
powershell -ExecutionPolicy Bypass -File tools\update_unity_export.ps1 -ExportPath "D:\Path\To\UnityExport"
```

`-ExportPath` is the folder that contains the exported `unityLibrary`
folder. The script:

- Mirrors the export onto `android/unityLibrary` with robocopy, which handles
  long paths. Files in `android/unityLibrary` that are not in the export are
  deleted, including build outputs.
- Re-applies the project's manifest edits: no MAIN/LAUNCHER intent filter,
  `exported="false"` on `UnityPlayerGameActivity`, and no `android:process`.
- Prints the folder size and a PASS/FAIL manifest check. It exits with code 1
  on FAIL.
- Prints warnings, but changes nothing, when the export needs something that
  `android/shared`, `android/gradle.properties` or
  `android/settings.gradle.kts` lacks. Examples are a new `shared/*.gradle`
  file, a new `unity.*` property, a different Unity NDK path or a new
  `:unityLibrary:*` sub-module. Fix those by hand.

Then rebuild with `flutter build apk --debug`.

## Enabling screenshot blocking

Built but switched off. To turn it on, change one line in
`lib/core/config/app_config.dart`:

```dart
const bool kBlockScreenCapture = true;
```

Set it back to `false` while gathering data and finishing the paper.

Android only. It covers the whole app. When on, it blocks:

- screenshots
- screen recording
- screen mirroring
- the recent-apps preview

It cannot stop:

- a photo of the screen taken with another device
- capture on a rooted phone

## Before a phone test

1. **Run the SQL first**, in the Supabase SQL editor, in this order. None of
   it runs by itself.
   1. Admin app `db/user_roles.sql` (`public.is_admin()`)
   2. `supabase/navigation_evaluation.sql`
   3. `supabase/visitor_sessions.sql`
   4. `supabase/sus_once_per_person.sql`, one section at a time
   5. `supabase/feedback_comments.sql`

2. **Check the flags** in `lib/core/config/app_config.dart`:

   | Flag | Now | For a phone test |
   | --- | --- | --- |
   | `kDevCoordinateTools` | Follows the build: on in debug, off in release | Use `--release` to see what users see |
   | `kBlockScreenCapture` | `false` | Leave `false` while gathering data, so screenshots still work |
   | `_forceSkipGeofence` | `true`: the campus check is off in every build | Leave `true` off campus. Set `false` to test the campus check, on campus |

3. **Run the app** with a phone connected:

   ```bash
   flutter run --release --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY --dart-define=MAPTILER_KEY=YOUR_MAPTILER_KEY
   ```

4. **Try these:**
   - **Sign-in:** sign in with a school Google account, close the app, and
     check you stay signed in. A non-student email picks a role and waits for
     an admin.
   - **Visitor:** tap "Continue as Visitor", close and reopen the app, and
     check the session continues. The 2D indoor map stays hidden.
   - **SUS:** finish a trip and answer the SUS. The next arrival offers the
     optional comment instead, and the SUS is not asked again.
   - **Indoor AR:** on the AR tab, search for a room in the test building.
     Start once with **Scan entrance QR** and once with **Choose my
     entrance**. Both should show the arrows to the room and end with
     "You have arrived".
   - **Offline:** with the app used online once, turn on airplane mode and
     restart it. The map, search and routes still work, the map stops
     zooming out at 16, and a SUS sent now reaches the server once back online.

## Verify

```bash
flutter analyze
flutter test
```
