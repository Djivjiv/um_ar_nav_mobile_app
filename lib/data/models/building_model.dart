import 'package:latlong2/latlong.dart';

import '../../core/config/ar_nav_config.dart';
import '../../core/utils/json_utils.dart';

class BuildingModel {
  final int id;
  final String name;
  final String? shortName;
  final String? displayName;

  /// Null when the building has no position yet (see [hasLocation]).
  final double? lat;
  final double? lng;
  final int floorCount;
  final String? openingHours;
  final String? contact;
  final List<String> description;
  final List<String> imageUrls;
  final bool isActive;
  final bool isAccessible;

  // AR overlay presentation (`buildings.ar_emoji`, `ar_label`,
  // `ar_arrival_radius_m`).
  final String? arEmoji;
  final String? arLabel;
  final double arArrivalRadiusM;

  const BuildingModel({
    required this.id,
    required this.name,
    this.shortName,
    this.displayName,
    this.lat,
    this.lng,
    this.floorCount = 1,
    this.openingHours,
    this.contact,
    this.description = const [],
    this.imageUrls = const [],
    this.isActive = true,
    this.isAccessible = false,
    this.arEmoji,
    this.arLabel,
    this.arArrivalRadiusM = ArNavConfig.defaultArrivalRadiusMeters,
  });

  /// Whether the building has a position on the map. Without one it gets
  /// no map pin and cannot be navigated to.
  bool get hasLocation => lat != null && lng != null;

  /// The map position, or null when [hasLocation] is false.
  LatLng? get location => hasLocation ? LatLng(lat!, lng!) : null;

  String get label => displayName ?? shortName ?? name;

  String? get firstImage => imageUrls.isNotEmpty ? imageUrls.first : null;

  factory BuildingModel.fromMap(Map<String, dynamic> m) {
    final position = _position(J.dbl(m['lat']), J.dbl(m['lng']));
    return BuildingModel(
      id: J.intOr(m['id']),
      name: J.strOr(m['name'], 'Unknown Building'),
      shortName: J.str(m['short_name']),
      displayName: J.str(m['display_name']),
      lat: position?.latitude,
      lng: position?.longitude,
      floorCount: J.intOr(m['floor_count'], 1),
      openingHours: J.str(m['opening_hours']),
      contact: J.str(m['contact']),
      description: J.strList(m['description']),
      imageUrls: J.strList(m['image_url']),
      isActive: J.boolOr(m['is_active'], true),
      isAccessible: J.boolOr(m['is_accessible']),
      arEmoji: _nonBlank(J.str(m['ar_emoji'])),
      arLabel: _nonBlank(J.str(m['ar_label'])),
      arArrivalRadiusM: _positiveOr(J.dbl(m['ar_arrival_radius_m']),
          ArNavConfig.defaultArrivalRadiusMeters),
    );
  }

  /// Both coordinates, or null when either is missing, out of range or the
  /// 0,0 placeholder older rows used for "no position".
  static LatLng? _position(double? lat, double? lng) {
    if (lat == null || lng == null) return null;
    if (!lat.isFinite || !lng.isFinite) return null;
    if (lat.abs() > 90 || lng.abs() > 180) return null;
    if (lat == 0 && lng == 0) return null;
    return LatLng(lat, lng);
  }

  static String? _nonBlank(String? s) =>
      (s == null || s.trim().isEmpty) ? null : s.trim();

  static double _positiveOr(double? v, double fallback) =>
      (v == null || v <= 0) ? fallback : v;
}
