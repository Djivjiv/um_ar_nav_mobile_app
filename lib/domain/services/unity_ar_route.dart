import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint;

import '../../core/config/ar_nav_config.dart';
import '../../core/utils/indoor_entrance.dart';
import '../../core/utils/indoor_route_helpers.dart';
import '../../core/utils/text_utils.dart';
import '../../data/models/floor_plan_model.dart';
import '../../data/models/indoor_edge_model.dart';
import '../../data/models/indoor_node_model.dart';
import '../../data/models/outdoor_node_model.dart';
import '../models/ar_messages.dart';
import '../models/stairs_catalog.dart';
import 'dijkstra_service.dart';

/// Pure builders for the indoor route sent to the Unity AR player, kept free
/// of widgets so they can be unit-tested without a device or Unity.
///
/// Indoor only: GPS-based outdoor AR (the `route` message with lat/lng
/// nodes) was removed.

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

  /// Measured staircase shapes (bundled asset), sent to Unity with a route
  /// that climbs one of them.
  final StairsCatalog stairs;

  const IndoorBuildingData({
    required this.floors,
    required this.edgesByPlanId,
    required this.outdoorNodes,
    this.stairs = StairsCatalog.empty,
  });
}

/// The outcome of a scanned entrance code: an indoor [route], or a [problem]
/// to show the user.
class QrIndoorRoute {
  final ARIndoorRouteMessage? route;
  final BuildingEntrance? entrance;
  final String? problem;

  /// What the route starts from when it isn't an [entrance] (the
  /// TEMPORARY test start node).
  final String? startName;

  const QrIndoorRoute.ok(ARIndoorRouteMessage this.route, this.entrance,
      [this.startName])
      : problem = null;
  const QrIndoorRoute.problem(String this.problem,
      [this.entrance, this.startName])
      : route = null;
}

/// The entrances of [buildingId] that indoor AR can start from: those linked
/// to a node on the indoor map, in [buildingEntrances] order.
List<BuildingEntrance> linkedEntrances(IndoorBuildingData data, int buildingId) {
  final floors = [
    for (final f in data.floors)
      if (f.plan.buildingId == buildingId) f,
  ];
  return [
    for (final e in buildingEntrances(
        buildingId: buildingId, outdoorNodes: data.outdoorNodes, floors: floors))
      if (e.isLinked) e,
  ];
}

/// One floor of an indoor route: the nodes walked on [plan], in order.
typedef IndoorRouteLeg = ({FloorPlanModel plan, List<IndoorNodeModel> path});

/// The metre positions of a route's nodes, and how many of its same-floor
/// steps used a measured edge length.
class ChainedRouteMetres {
  /// One per node, in route order across all legs.
  final List<({double xm, double ym})> positions;
  final int measuredEdges;

  /// Same-floor steps (consecutive node pairs on one floor).
  final int edges;

  const ChainedRouteMetres(this.positions, this.measuredEdges, this.edges);
}

/// Each node's `xm` / `ym`, chained along the route.
///
/// The first node of the first leg sits at its pixels × its floor's scale.
/// Each next node on the same floor is the previous position plus the unit
/// direction of the step (from the pixel positions, same axes) times the
/// step's length: the measured `real_length_m` of the edge joining them
/// when set, else the pixel gap × the floor's scale. The first node of a
/// later leg (the stair or elevator on the new floor) starts at the previous
/// leg's last node, so stairs line up in one shared frame.
///
/// With no measured edges a single-floor route gives exactly pixels × scale,
/// as before.
ChainedRouteMetres chainRouteMetres(
  List<IndoorRouteLeg> legs,
  Map<int, List<IndoorEdgeModel>> edgesByPlanId,
) {
  final positions = <({double xm, double ym})>[];
  var measured = 0;
  var steps = 0;
  for (final leg in legs) {
    final mpp = leg.plan.effectiveMetersPerPixel;
    final edges = edgesByPlanId[leg.plan.id] ?? const <IndoorEdgeModel>[];
    // Position = pixels × scale + offset. An unmeasured step keeps the
    // offset, which is the same as moving pixel gap × scale along the step.
    var ox = 0.0, oy = 0.0;
    for (var i = 0; i < leg.path.length; i++) {
      final n = leg.path[i];
      if (i == 0) {
        if (positions.isNotEmpty) {
          ox = positions.last.xm - n.x * mpp;
          oy = positions.last.ym - n.y * mpp;
        }
      } else {
        final p = leg.path[i - 1];
        steps++;
        double? real;
        for (final e in edges) {
          if (e.isActive && e.joins(p.id, n.id)) {
            real = e.realLengthM;
            break;
          }
        }
        if (real != null) {
          measured++;
          final dx = n.x - p.x, dy = n.y - p.y;
          final d = math.sqrt(dx * dx + dy * dy);
          final prev = positions.last;
          // Nodes on the same pixel give no direction: stay put.
          final xm = d == 0 ? prev.xm : prev.xm + dx / d * real;
          final ym = d == 0 ? prev.ym : prev.ym + dy / d * real;
          ox = xm - n.x * mpp;
          oy = ym - n.y * mpp;
        }
      }
      positions.add((xm: n.x * mpp + ox, ym: n.y * mpp + oy));
    }
  }
  return ChainedRouteMetres(positions, measured, steps);
}

/// The staircase of [stairs] that [legs] climb: the last node of one leg is
/// its `_up` node and the first node of the next, higher leg its `_down`
/// node. Null for a single-floor route, going down, or unknown stairs.
ARStairs? climbedStairs(List<IndoorRouteLeg> legs, StairsCatalog stairs) {
  for (var i = 1; i < legs.length; i++) {
    final below = legs[i - 1], above = legs[i];
    if (above.plan.floorNumber <= below.plan.floorNumber) continue;
    if (below.path.isEmpty || above.path.isEmpty) continue;
    final s = stairs.goingUp(below.path.last.id, above.path.first.id);
    if (s != null) return s;
  }
  return null;
}

/// The `indoor_route` message for [legs] (start floor first), with
/// `xm` / `ym` from [chainRouteMetres], and the shape of the staircase it
/// climbs when [stairs] knows it ([climbedStairs]). Logs one summary line.
ARIndoorRouteMessage buildIndoorRouteMessage({
  required String building,
  required List<IndoorRouteLeg> legs,
  required Map<int, List<IndoorEdgeModel>> edgesByPlanId,
  required String destinationName,
  StairsCatalog stairs = StairsCatalog.empty,
}) {
  final climbed = climbedStairs(legs, stairs);
  final chained = chainRouteMetres(legs, edgesByPlanId);
  final startPlan = legs.first.plan;
  final nodes = <ARIndoorNode>[];
  var k = 0;
  for (final leg in legs) {
    for (final n in leg.path) {
      final pos = chained.positions[k++];
      nodes.add(ARIndoorNode(
        id: n.id,
        x: n.x,
        y: n.y,
        xm: pos.xm,
        ym: pos.ym,
        floor: leg.plan.floorNumber,
        label: n.displayLabel,
        stairGroup: cleanText(n.stairGroup) ?? '',
      ));
    }
  }
  debugPrint('Indoor route nodes=${nodes.length} '
      'measured=${chained.measuredEdges} of ${chained.edges} edges'
      '${climbed == null ? '' : ' stairs=${climbed.name}'}');
  return ARIndoorRouteMessage(
    building: building,
    floor: startPlan.floorNumber,
    metersPerPixel: startPlan.effectiveMetersPerPixel,
    floorScaleCalibrated: legs.every((l) => l.plan.isCalibrated),
    destinationName: destinationName,
    arriveRadiusMeters: ArNavConfig.indoorArrivalRadiusMeters,
    nodes: nodes,
    stairs: climbed,
  );
}

/// "Choose my entrance": the indoor route from the entrance the user picked
/// ([entranceNodeId], its indoor or paired outdoor node), with exactly the
/// same checks and route as a scanned code for that entrance.
QrIndoorRoute planChosenEntranceIndoorRoute({
  required int buildingId,
  required String entranceNodeId,
  required IndoorBuildingData data,
  String? destinationId,
  String? destinationType,
  required String destinationName,
}) =>
    planEntranceIndoorRoute(
      qr: EntranceQr(buildingId: buildingId, nodeId: entranceNodeId),
      data: data,
      destinationId: destinationId,
      destinationType: destinationType,
      destinationName: destinationName,
    );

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

  final targets = _destinationTargets(floors, destinationId, destinationType);
  if (targets.isEmpty) {
    return QrIndoorRoute.problem(
        qrDestinationNotMappedMessage(destinationName), entrance);
  }

  return _routeFromStart(
    buildingId: qr.buildingId,
    floors: floors,
    data: data,
    startPlan: entrance.plan!,
    startNode: entrance.indoorNode!,
    targets: targets,
    destinationName: destinationName,
    entrance: entrance,
  );
}

/// The destination's indoor nodes (active, navigable, linked to it).
List<({FloorPlanModel plan, IndoorNodeModel node})> _destinationTargets(
  List<FloorNodes> floors,
  String? destinationId,
  String? destinationType,
) =>
    [
      if (destinationId != null &&
          hasIndoorDestination(destinationType, destinationId))
        for (final f in floors)
          for (final n in f.nodes)
            if (n.isNavigable &&
                n.isActive &&
                nodeLinksTo(n, destinationId, destinationType))
              (plan: f.plan, node: n),
    ];

/// The route from [startNode] on [startPlan] to the nearest of [targets],
/// over one stairs / elevator group when the destination is on another
/// floor. Shared by the entrance flows and the TEMPORARY test start.
QrIndoorRoute _routeFromStart({
  required int buildingId,
  required List<FloorNodes> floors,
  required IndoorBuildingData data,
  required FloorPlanModel startPlan,
  required IndoorNodeModel startNode,
  required List<({FloorPlanModel plan, IndoorNodeModel node})> targets,
  required String destinationName,
  BuildingEntrance? entrance,
  String? startName,
}) {
  QrIndoorRoute fail(String problem) =>
      QrIndoorRoute.problem(problem, entrance, startName);
  List<IndoorNodeModel> nodesOf(FloorPlanModel plan) => [
        for (final f in floors)
          if (f.plan.id == plan.id) ...f.nodes,
      ];
  List<IndoorEdgeModel> edgesOf(FloorPlanModel plan) =>
      data.edgesByPlanId[plan.id] ?? const [];

  ARIndoorRouteMessage message(List<IndoorRouteLeg> legs) =>
      buildIndoorRouteMessage(
        building: buildingId.toString(),
        legs: legs,
        edgesByPlanId: data.edgesByPlanId,
        destinationName: destinationName,
        stairs: data.stairs,
      );

  final sameFloor = {
    for (final t in targets)
      if (t.plan.id == startPlan.id) t.node.id,
  };
  if (sameFloor.isNotEmpty) {
    final path = _nearestPath(nodesOf(startPlan), edgesOf(startPlan),
        startNode.id, sameFloor, startPlan.effectiveMetersPerPixel);
    if (path == null) return fail(qrNoPathMessage);
    return QrIndoorRoute.ok(
        message([(plan: startPlan, path: path)]), entrance, startName);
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
      nodes: startNodes,
      edges: edgesOf(startPlan),
      fromId: startNode.id,
      metersPerPixel: startPlan.effectiveMetersPerPixel);
  final toRoom = <String, double>{};
  double costFromTransport(IndoorNodeModel n) => toRoom.putIfAbsent(n.id, () {
        final dij = DijkstraService.indoorDistances(
            nodes: destNodes,
            edges: edgesOf(destPlan),
            fromId: n.id,
            metersPerPixel: destPlan.effectiveMetersPerPixel);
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
    return fail(qrNoTransportMessage);
  }

  final first = _nearestPath(startNodes, edgesOf(startPlan), startNode.id,
      {choice.startFloorNode.id}, startPlan.effectiveMetersPerPixel);
  final second = _nearestPath(
      destNodes, edgesOf(destPlan), choice.destFloorNode.id, destTargets,
      destPlan.effectiveMetersPerPixel);
  if (first == null || second == null) {
    return fail(qrNoPathMessage);
  }
  return QrIndoorRoute.ok(
    message([
      (plan: startPlan, path: first),
      (plan: destPlan, path: second),
    ]),
    entrance,
    startName,
  );
}

// ─────────────── TEMPORARY: test start from any node ───────────────
//
// Developer testing only (`kAllowTestStartNode`): start indoor AR from any
// active node instead of an entrance. Remove with the flag before release.

/// The floor the test start list always includes, besides the
/// destination's floor.
const int testStartFloorNumber = 1;

/// One node the test start can begin at.
typedef TestStartNode = ({FloorPlanModel plan, IndoorNodeModel node});

/// The node's name when set, else its label (else [IndoorNodeModel.displayLabel]).
String _testStartNodeName(IndoorNodeModel n) =>
    cleanText(n.name) ?? cleanText(n.label) ?? n.displayLabel;

/// "name or label (…last 6 of id)", e.g. "First Entrance (…362787)".
String testStartNodeTitle(IndoorNodeModel n) {
  final id = n.id;
  final tail = id.length > 6 ? id.substring(id.length - 6) : id;
  return '${_testStartNodeName(n)} (…$tail)';
}

/// Case-insensitive match on the name, the label or the full node id.
bool testStartNodeMatches(IndoorNodeModel n, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return [n.name, n.label, n.id, testStartNodeTitle(n)]
      .any((s) => s != null && s.toLowerCase().contains(q));
}

/// The active nodes of [buildingId] on floor [testStartFloorNumber] and on
/// the destination's floor(s), sorted by the shown name (name, else label)
/// then id.
List<TestStartNode> testStartNodes({
  required IndoorBuildingData data,
  required int buildingId,
  String? destinationId,
  String? destinationType,
}) {
  final floors = [
    for (final f in data.floors)
      if (f.plan.buildingId == buildingId) f,
  ];
  final destFloors = {
    for (final t in _destinationTargets(floors, destinationId, destinationType))
      t.plan.id,
  };
  final list = <TestStartNode>[
    for (final f in floors)
      if (f.plan.floorNumber == testStartFloorNumber ||
          destFloors.contains(f.plan.id))
        for (final n in f.nodes)
          if (n.isActive) (plan: f.plan, node: n),
  ];
  String sortName(IndoorNodeModel n) => _testStartNodeName(n).toLowerCase();
  list.sort((a, b) {
    final c = sortName(a.node).compareTo(sortName(b.node));
    return c != 0 ? c : a.node.id.compareTo(b.node.id);
  });
  return list;
}

/// The indoor route from any node ([startNodeId]) to the destination, with
/// the same planner, Dijkstra and `indoor_route` message as an entrance.
/// Logs `Indoor TEST start node=<id> floor=<n>`.
QrIndoorRoute planTestStartIndoorRoute({
  required int buildingId,
  required String startNodeId,
  required IndoorBuildingData data,
  String? destinationId,
  String? destinationType,
  required String destinationName,
}) {
  final floors = [
    for (final f in data.floors)
      if (f.plan.buildingId == buildingId) f,
  ];
  TestStartNode? start;
  for (final f in floors) {
    for (final n in f.nodes) {
      if (n.id == startNodeId && n.isActive) start = (plan: f.plan, node: n);
    }
  }
  if (start == null) return const QrIndoorRoute.problem(qrUnknownMessage);
  final startName = testStartNodeTitle(start.node);
  debugPrint('Indoor TEST start node=${start.node.id} '
      'floor=${start.plan.floorNumber}');

  final targets = _destinationTargets(floors, destinationId, destinationType);
  if (targets.isEmpty) {
    return QrIndoorRoute.problem(
        qrDestinationNotMappedMessage(destinationName), null, startName);
  }
  return _routeFromStart(
    buildingId: buildingId,
    floors: floors,
    data: data,
    startPlan: start.plan,
    startNode: start.node,
    targets: targets,
    destinationName: destinationName,
    startName: startName,
  );
}

/// The shortest path on one floor from [fromId] to the nearest of
/// [targets], or null when none can be reached. [metersPerPixel] is the
/// floor's scale, so measured edges route by their real length.
List<IndoorNodeModel>? _nearestPath(
  List<IndoorNodeModel> nodes,
  List<IndoorEdgeModel> edges,
  String fromId,
  Set<String> targets,
  double metersPerPixel,
) {
  final byId = {for (final n in nodes) n.id: n};
  final from = byId[fromId];
  if (from == null) return null;
  if (targets.contains(fromId)) return [from];

  final dij =
      DijkstraService.indoorDistances(
      nodes: nodes, edges: edges, fromId: fromId, metersPerPixel: metersPerPixel);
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
