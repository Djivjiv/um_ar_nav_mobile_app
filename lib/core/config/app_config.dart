import 'package:flutter/foundation.dart';

// Set to true right before deployment. Set back to false while gathering data and finishing the paper.
const bool kBlockScreenCapture = false;

/// The temporary coordinates overlay and the AR long-press tuning overlay.
/// Debug builds only.
const bool kDevCoordinateTools = kDebugMode;

/// TEMPORARY indoor AR testing: "Test: start from any node" in the
/// "Choose my entrance" sheet. Debug builds only; set to `false` to hide it
/// in debug builds too.
const bool kAllowTestStartNode = kDebugMode;

class AppConfig {
  AppConfig._();

  // ╔══════════════════════════════════╗
  // ║  DEVELOPMENT FLAG                ║
  // ║  true  = skip geofence (testing) ║
  // ║  false = enforce geofence (prod) ║
  // ╚══════════════════════════════════╝
  // This is the ONLY switch — the geofence is enforced in debug builds too
  // unless this is set to true.
  static const bool _forceSkipGeofence = true;

  static bool get skipGeofenceCheck => _forceSkipGeofence;

  // Session durations.
  static const int userSessionHours = 8;
  static const int visitorSessionHours = 2;

  static const String appVersion = '1.0.0';
  static const String appName = 'UM-AR Nav';
  static const String campusName = 'University of Mindanao Matina Campus';
}
