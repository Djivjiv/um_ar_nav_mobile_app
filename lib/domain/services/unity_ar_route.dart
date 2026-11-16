import 'package:latlong2/latlong.dart';

import '../../core/config/ar_nav_config.dart';
import '../../core/utils/indoor_entrance.dart';
import '../../core/utils/indoor_route_helpers.dart';
import '../../core/utils/text_utils.dart';
import '../../data/models/floor_plan_model.dart';
import '../../data/models/indoor_edge_model.dart';
import '../../data/models/indoor_node_model.dart';
import '../../data/models/outdoor_ar_network_model.dart';
import '../../data/models/outdoor_node_model.dart';
import '../models/ar_messages.dart';
import 'ar_network_routing.dart';
import 'dijkstra_service.dart';

/// Pure builders for the routes sent to the Unity AR player — kept free of
/// widgets so they can be unit-tested without a device or Unity.

// ───────────────────────── outdoor ─────────────────────────

/// The outdoor `route` message: the AR path network nodes of [plan] when it
/// followed the network, else the outdoor route's own points (ids from
/// [routeNodeIds] when they line up, else `p0`, `p1`, …).
ARRouteMessage buildOutdoorRouteMessage({
  required ArRoutePlan plan,
  required List<OutdoorArNodeModel> networkNodes,
  required List<LatLng> routePoints,
  List<String> routeNodeIds = const [],
  required String destinationName,
  double arriveRadiusMeters = ArNavConfig.defaultArrivalRadiusMeters,
}) {
  var nodes = <ARRouteNode>[];
  if (plan.usedNetwork) {
    final byId = {for (final n in networkNodes) n.id: n};
    for (final id in plan.nodeIds) {
      final n = byId[id];
      if (n == null) continue;
      nodes.add(ARRouteNode(
          id: n.id, lat: n.lat, lng: n.lng, label: cleanText(n.label) ?? ''));
    }
  }
  if (nodes.length < 2) {
    final ids = routeNodeIds.length == routePoints.length ? routeNodeIds : null;
    nodes = [
      for (var i = 0; i < routePoints.length; i++)
        ARRouteNode(
          id: ids?[i] ?? 'p$i',
          lat: routePoints[i].latitude,
          lng: routePoints[i].longitude,
        ),
    ];
  }
  if (nodes.isNotEmpty && nodes.last.label.isEmpty) {
    final last = nodes.removeLast();
    nodes.add(ARRouteNode(
        id: last.id, lat: last.lat, lng: last.lng, label: destinationName));
  }
  return ARRouteMessage(
    nodes: nodes,
    destinationName: destinationName,
    arriveRadiusMeters: arriveRadiusMeters,
  );
}

// ───────────────────────── entrance QR codes ─────────────────────────

const String qrUnknownMessage =
    "This QR code isn't a UM AR entrance code.";
const String qrNotEntranceMessage =
    "This QR code isn't on one of the building's entrances.";
const String qrOtherBuildingMessage =
    'This entrance belongs to another building, not your destination.';
const String qrNoPathMessage =
    'Could not find an indoor path from this entrance.';
const String qrNoTransportMessage =
    'No stairs or elevator connect these floors on the indoor map.';

String qrAtEntranceMessage(String entrance) =>
    "You're at $entrance. Choose a room or facility on the map for indoor "
    'directions.';

String qrDestinationNotMappedMessage(String destination) =>
    "$destination isn't on the indoor map yet.";

/// Whether the trip goes on indoors after the building: a room or facility
/// destination. Any other type (a building, a gate) ends at the building.
bool hasIndoorDestination(String? type, String? id) =>
    cleanText(id) != null && linkedTableForType(type) != null;

/// `UM_AR://{building}/entrance/{node}`, parsed only — nothing in it is
/// trusted until [planEntranceIndoorRoute] finds it in the loaded data.
class EntranceQr {
  final int buildingId;
  final String nodeId;

  const EntranceQr({required this.buildingId, required this.nodeId});
}

final RegExp _entranceQr =
    RegExp(r'^UM_AR://([0-9]{1,9})/entrance/([A-Za-z0-9_-]{1,128})$');

/// The building and node of an entrance code, or null for anything else.
EntranceQr? parseEntranceQr(String? raw) {
  final match = _entranceQr.firstMatch(raw?.trim() ?? '');
  if (match == null) return null;
  final building = int.parse(match.group(1)!);
  if (building <= 0) return null;
  return EntranceQr(buildingId: building, nodeId: match.group(2)!);
}

/// A building's indoor map, as the QR check needs it.
class IndoorBuildingData {
  final List<FloorNodes> floors;

  /// Edges of each floor, by `building_floors.id`.
  final Map<int, List<IndoorEdgeModel>> edgesByPlanId;

  /// The campus outdoor nodes, for the entrance pairing.
  final List<OutdoorNodeModel> outdoorNodes;

  const IndoorBuildingData({
    required this.floors,
    required this.edgesByPlanId,
    required this.outdoorNodes,
  });
}

/// The outcome of a scanned entrance code: an indoor [route], or a [problem]
/// to show the user.
class QrIndoorRoute {
  final ARIndoorRouteMessage? route;
  final BuildingEntrance? entrance;
  final String? problem;

  const QrIndoorRoute.ok(ARIndoorRouteMessage this.route, this.entrance)
      : problem = null;
  const QrIndoorRoute.problem(String this.problem, [this.entrance])
      : route = null;
}

/// The indoor route from the entrance of [qr] to the destination room or
/// facility ([destinationId] of [destinationType]).
///
/// The entrance must be one [buildingEntrances] finds for the building (the
/// same pairing the 2D indoor start uses), and it must be linked to the
/// indoor map. A destination on another floor goes over one stairs group
/// (else elevator group) present on both floors ([chooseStairGroup]).
QrIndoorRoute planEntranceIndoorRoute({
  required EntranceQr qr,
  required IndoorBuildingData data,
  String? destinationId,
  String? destinationType,
  required String destinationName,
}) {
  // Only the floors of the building the code names.
  final floors = [
    for (final f in data.floors)
      if (f.plan.buildingId == qr.buildingId) f,
  ];
  if (floors.every((f) => f.nodes.isEmpty)) {
    return const QrIndoorRoute.problem(noEntranceDataMessage);
  }

  final entrances = buildingEntrances(
    buildingId: qr.buildingId,
    outdoorNodes: data.outdoorNodes,
    floors: floors,
  );
  BuildingEntrance? entrance;
  for (final e in entrances) {
    if (e.indoorNode?.id == qr.nodeId || e.outdoorNode?.id == qr.nodeId) {
      entrance = e;
      break;
    }
  }
  if (entrance == null) {
    final known = floors.any((f) => f.nodes.any((n) => n.id == qr.nodeId));
    return QrIndoorRoute.problem(
        known ? qrNotEntranceMessage : qrUnknownMessage);
  }
  if (!entrance.isLinked) {
    return QrIndoorRoute.problem(
        entranceNotLinkedMessage(entrance.name), entrance);
  }
  if (destinationId == null ||
      !hasIndoorDestination(destinationType, destinationId)) {
    return QrIndoorRoute.problem(qrAtEntranceMessage(entrance.name), entrance);
  }

  final targets = [
    for (final f in floors)
      for (final n in f.nodes)
        if (n.isNavigable &&
            n.isActive &&
            nodeLinksTo(n, destinationId, destinationType))
          (plan: f.plan, node: n),
  ];
  if (targets.isEmpty) {
    return QrIndoorRoute.problem(
        qrDestinationNotMappedMessage(destinationName), entrance);
  }

  final startPlan = entrance.plan!;
  final startNode = entrance.indoorNode!;
  List<IndoorNodeModel> nodesOf(FloorPlanModel plan) => [
        for (final f in floors)
          if (f.plan.id == plan.id) ...f.nodes,
      ];
  List<IndoorEdgeModel> edgesOf(FloorPlanModel plan) =>
      data.edgesByPlanId[plan.id] ?? const [];

  ARIndoorRouteMessage message(
    List<({FloorPlanModel plan, List<IndoorNodeModel> path})> legs,
  ) =>
      ARIndoorRouteMessage(
        building: qr.buildingId.toString(),
        floor: startPlan.floorNumber,
        metersPerPixel: startPlan.effectiveMetersPerPixel,
        floorScaleCalibrated: legs.every((l) => l.plan.isCalibrated),
        nodes: [
          for (final leg in legs)
            for (final n in leg.path)
              ARIndoorNode(
                id: n.id,
                x: n.x,
                y: n.y,
                floor: leg.plan.floorNumber,
                label: n.displayLabel,
                stairGroup: cleanText(n.stairGroup) ?? '',
              ),
        ],
      );

  final sameFloor = {
    for (final t in targets)
      if (t.plan.id == startPlan.id) t.node.id,
  };
  if (sameFloor.isNotEmpty) {
    final path = _nearestPath(
        nodesOf(startPlan), edgesOf(startPlan), startNode.id, sameFloor);
    if (path == null) return QrIndoorRoute.problem(qrNoPathMessage, entrance);
    return QrIndoorRoute.ok(
        message([(plan: startPlan, path: path)]), entrance);
  }

  // Another floor: the floor of the first destination node.
  final destPlan = targets.first.plan;
  final destTargets = {
    for (final t in targets)
      if (t.plan.id == destPlan.id) t.node.id,
  };
  final startNodes = nodesOf(startPlan);
  final destNodes = nodesOf(destPlan);
  final fromStart = DijkstraService.indoorDistances(
      nodes: startNodes, edges: edgesOf(startPlan), fromId: startNode.id);
  final toRoom = <String, double>{};
  double costFromTransport(IndoorNodeModel n) => toRoom.putIfAbsent(n.id, () {
        final dij = DijkstraService.indoorDistances(
            nodes: destNodes, edges: edgesOf(destPlan), fromId: n.id);
        var best = double.infinity;
        for (final id in destTargets) {
          final d = dij?.dist[id] ?? double.infinity;
          if (d < best) best = d;
        }
        return best;
      });
  StairGroupChoice? choose(String transport) => chooseStairGroup(
        startFloorNodes: startNodes,
        destFloorNodes: destNodes,
        transport: transport,
        costToTransport: (n) => fromStart?.dist[n.id] ?? double.infinity,
        costFromTransport: costFromTransport,
      );
  final choice = choose('stairs') ?? choose('elevator');
  if (choice == null) {
    return QrIndoorRoute.problem(qrNoTransportMessage, entrance);
  }

  final first = _nearestPath(startNodes, edgesOf(startPlan), startNode.id,
      {choice.startFloorNode.id});
  final second = _nearestPath(
      destNodes, edgesOf(destPlan), choice.destFloorNode.id, destTargets);
  if (first == null || second == null) {
    return QrIndoorRoute.problem(qrNoPathMessage, entrance);
  }
  return QrIndoorRoute.ok(
    message([
      (plan: startPlan, path: first),
      (plan: destPlan, path: second),
    ]),
    entrance,
  );
}

/// The shortest path on one floor from [fromId] to the nearest of
/// [targets], or null when none can be reached.
List<IndoorNodeModel>? _nearestPath(
  List<IndoorNodeModel> nodes,
  List<IndoorEdgeModel> edges,
  String fromId,
  Set<String> targets,
) {
  final byId = {for (final n in nodes) n.id: n};
  final from = byId[fromId];
  if (from == null) return null;
  if (targets.contains(fromId)) return [from];

  final dij =
      DijkstraService.indoorDistances(nodes: nodes, edges: edges, fromId: fromId);
  if (dij == null) return null;
  String? best;
  var bestDistance = double.infinity;
  for (final id in targets) {
    final d = dij.dist[id] ?? double.infinity;
    if (d < bestDistance) {
      bestDistance = d;
      best = id;
    }
  }
  if (best == null) return null;

  final path = <IndoorNodeModel>[];
  String? cur = best;
  while (cur != null && path.length <= nodes.length) {
    final n = byId[cur];
    if (n == null) return null;
    path.insert(0, n);
    if (cur == fromId) return path;
    cur = dij.prev[cur];
  }
  return null;
}
