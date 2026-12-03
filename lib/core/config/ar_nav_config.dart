/// Tunable navigation values: GPS snapping, off-route detection and arrival
/// radius for 2D routing (the GPS-based outdoor AR screen that first used
/// them was removed). Kept in one place so they can be adjusted after
/// on-campus testing.
class ArNavConfig {
  ArNavConfig._();

  // ── Camera overlay ──

  /// Horizontal field of view of the camera preview, in degrees. Used to
  /// place AR markers horizontally; targets outside it get an edge arrow.
  static const double cameraHorizontalFovDeg = 60;

  // ── Route following ──

  /// How far ahead of the snapped position (along the route) the target
  /// waypoint sits. The arrow and main marker point at that target.
  static const double lookAheadMeters = 12;

  /// Distance from the route beyond which the user is "off the route".
  static const double offRouteMeters = 25;

  /// The user is back on the route once closer than
  /// `offRouteMeters - offRouteHysteresisMeters` (prevents banner flicker).
  static const double offRouteHysteresisMeters = 5;

  /// GPS fixes less accurate than this don't count towards off-route
  /// detection or the navigation error count.
  static const double offRouteMaxAccuracyMeters = 30;

  /// Fill-in spacing when a route polyline is densified.
  static const double fallbackPointSpacingMeters = 6;

  /// Snapping prefers the part of the route near the previous snap
  /// (`[prev - back, prev + ahead]` metres along the route) so it does not
  /// jump onto another stretch of the route that passes close by…
  static const double snapSearchBackMeters = 10;
  static const double snapSearchAheadMeters = 50;

  /// …unless the global nearest segment is closer by more than this.
  static const double snapContinuityMeters = 8;

  // ── Smoothing ──

  /// Number of recent GPS fixes averaged into the smoothed position.
  static const int gpsSmoothingWindow = 5;

  /// Requested GPS update interval / distance filter. A 5-fix window at
  /// ~1 s per fix lags roughly 2–3 s (≈3 m at walking pace).
  static const Duration gpsInterval = Duration(seconds: 1);
  static const int gpsDistanceFilterMeters = 0;

  /// Low-pass factor for the compass heading, 0–1. Higher = more
  /// responsive, lower = steadier.
  static const double headingSmoothingAlpha = 0.2;

  // ── Arrival / display ──

  /// Used when `buildings.ar_arrival_radius_m` is missing or not positive.
  static const double defaultArrivalRadiusMeters = 8;

  /// Used when `buildings.ar_emoji` is missing.
  static const String defaultEmoji = '📍';

  // ── Indoor AR (Unity) ──

  /// `arriveRadiusMeters` in the `indoor_route` message: Unity reports
  /// `arrived` within this distance of the room.
  static const double indoorArrivalRadiusMeters = 3.0;

  /// Indoor AR off-route event: Unity's remaining distance has grown this
  /// far above the closest the user has been to the room. Indoors there is
  /// no GPS position on the route, so this stands in for the 2D
  /// distance-from-route check.
  static const double indoorOffRouteMeters = 4;

  /// Back on route once the remaining distance is within
  /// `indoorOffRouteMeters - indoorOffRouteHysteresisMeters` of the closest.
  static const double indoorOffRouteHysteresisMeters = 2;
}
