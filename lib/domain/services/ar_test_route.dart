import 'package:latlong2/latlong.dart';

import '../../core/config/ar_nav_config.dart';
import '../models/ar_messages.dart';

/// Distances of the debug AR test route's points due north of the phone.
const List<double> arTestRouteMeters = [10, 20, 30];

/// The debug-only AR test route (the AR tab's "AR test route" button):
/// "Test 1", "Test 2" and "Test 3", 10, 20 and 30 m due north of [here].
/// The same `route` message a real trip sends, so it exercises the bridge
/// and Unity without the database or the campus path network.
ARRouteMessage buildArTestRoute(LatLng here) {
  const distance = Distance();
  final nodes = <ARRouteNode>[];
  for (final (i, meters) in arTestRouteMeters.indexed) {
    final p = distance.offset(here, meters, 0);
    nodes.add(ARRouteNode(
      id: 'test_${i + 1}',
      lat: p.latitude,
      lng: p.longitude,
      label: 'Test ${i + 1}',
    ));
  }
  return ARRouteMessage(
    nodes: nodes,
    destinationName: nodes.last.label,
    arriveRadiusMeters: ArNavConfig.defaultArrivalRadiusMeters,
  );
}
