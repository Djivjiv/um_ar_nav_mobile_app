import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../../core/constants/app_colors.dart';
import '../../data/models/building_model.dart';

/// Shown in place of a map position for a building (or a room / facility in
/// one) whose `lat` / `lng` are not set.
const String locationNotSetMessage = 'Location not set yet';

/// Why Navigate is disabled for such a place.
String navigateNeedsLocationReason(String buildingName) =>
    "$buildingName's location isn't set yet, so directions aren't available.";

/// Whether a trip to [building] can start: it must be known and placed on the
/// map. A null building (not found) can't be navigated to either.
bool canNavigateTo(BuildingModel? building) => building?.hasLocation == true;

/// The route planner's message for an endpoint with no map position: the
/// reason when its [building] has no position yet, else the general one.
String unplacedEndpointMessage(BuildingModel? building) =>
    building != null && !building.hasLocation
    ? navigateNeedsLocationReason(building.label)
    : 'Could not resolve those locations on the map.';

/// The building with [id] in [buildings], or null when it isn't there.
BuildingModel? placeBuilding(List<BuildingModel> buildings, Object id) {
  for (final b in buildings) {
    if (b.id.toString() == id.toString()) return b;
  }
  return null;
}

/// Where a search result sits on the map: a building's own `lat` / `lng`
/// (both, as numbers), else its [building]'s position. Null when neither is
/// known — rooms and facilities never borrow another building's position.
LatLng? placeLocation(Map<String, dynamic> place, BuildingModel? building) {
  if (place['type'] == 'building') {
    final lat = place['lat'];
    final lng = place['lng'];
    if (lat is num && lng is num) return LatLng(lat.toDouble(), lng.toDouble());
  }
  return building?.location;
}

/// "Location not set yet", with the reason Navigate is off.
class LocationNotSetNote extends StatelessWidget {
  final String buildingName;

  const LocationNotSetNote({super.key, required this.buildingName});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E7),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.location_off_outlined,
            size: 18,
            color: AppColors.accentGold,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  locationNotSetMessage,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  navigateNeedsLocationReason(buildingName),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
