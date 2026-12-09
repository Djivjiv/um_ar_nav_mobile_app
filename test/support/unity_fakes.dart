import 'dart:async';
import 'dart:convert';

import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_node_model.dart';
import 'package:um_ar_mobile_app/domain/models/ar_messages.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';
import 'package:um_ar_mobile_app/services/unity_bridge_service.dart';

/// Stands in for the native bridge and the Unity player (not in this repo):
/// records every message Flutter sends, and lets a test play Unity's side.
class FakeUnityBridge implements UnityBridgeService {
  FakeUnityBridge(
      {this.available = true, this.delivers = true, this.running = false});

  final bool available;

  /// False: Unity "isn't there" when a message is sent.
  bool delivers;

  final controller = StreamController<Map<String, dynamic>>.broadcast();

  /// Launches: the map handed to startIndoorNavigation.
  final launches = <Map<String, dynamic>>[];

  /// Messages sent to the player, as the decoded JSON Unity would receive.
  final sent = <Map<String, dynamic>>[];
  int stops = 0;

  /// `hide` calls: Unity sent behind the app, never destroyed.
  int hides = 0;

  /// The player already exists (hidden by an earlier visit), as
  /// `isUnityRunning` answers.
  bool running;

  /// Launches and sends in order: `launch`, then each message's type.
  final log = <String>[];

  List<String> get sentTypes => [for (final m in sent) m['type'] as String];

  /// Unity → Flutter, as `UnityBridge.onUnityMessage` forwards it.
  void unity(Map<String, dynamic> message) =>
      controller.add({...message, 'event': message['type']});

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;
  @override
  Future<bool> isAvailable() async => available;
  @override
  Future<bool> startIndoorNavigation(Map<String, dynamic> data) async {
    launches.add(data);
    log.add('launch');
    return available;
  }

  @override
  Future<bool> stopNavigation() async {
    stops++;
    return true;
  }

  @override
  Future<bool> hide() async {
    hides++;
    return true;
  }

  @override
  Future<bool> isRunning() async => running;

  @override
  Future<bool> send(AROutgoingMessage message) async {
    if (!delivers) return false;
    sent.add(jsonDecode(message.toJsonString()) as Map<String, dynamic>);
    log.add(message.type);
    return true;
  }

  @override
  Future<bool> sendIndoorRoute(ARIndoorRouteMessage route) => send(route);
  @override
  Future<bool> clear() => send(const ARClearMessage());
  @override
  Future<bool> realign() => send(const ARRealignMessage());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ── A small building (id 5) for entrance QR codes ──────────────────────
//
// Floor 1 (calibrated, 0.04 m/px):  E1 — H1 — S1 (stairs A)
//                                         | \
//                                       R101  X1
// Floor 2 (no scale):               S2 (stairs A) — H2 — R201
//
// E1 is the entrance paired with outdoor node O1. O3 is an entrance with no
// indoor node. X1 is an ordinary node. R101 / R201 are rooms 101 / 201.

const int qrBuildingId = 5;

const floor1 = FloorPlanModel(
    id: 50, buildingId: qrBuildingId, floorNumber: 1, metersPerPixel: 0.04);
const floor2 = FloorPlanModel(id: 51, buildingId: qrBuildingId, floorNumber: 2);

IndoorNodeModel _node(String id, double x, double y,
        {String? name,
        String? label,
        String? stairGroup,
        int? room,
        String? outdoor,
        bool active = true}) =>
    IndoorNodeModel(
      id: id,
      buildingId: qrBuildingId,
      name: name,
      label: label,
      x: x,
      y: y,
      stairGroup: stairGroup,
      linkedRoomId: room,
      linkedTable: room == null ? null : 'rooms',
      outdoorNodeId: outdoor,
      isActive: active,
    );

IndoorEdgeModel _edge(String a, String b) =>
    IndoorEdgeModel(id: '$a-$b', fromNode: a, toNode: b, weight: 0);

IndoorBuildingData qrBuilding({
  bool entranceActive = true,
  FloorPlanModel firstFloor = floor1,
}) =>
    IndoorBuildingData(
      floors: [
        (
          plan: firstFloor,
          nodes: [
            _node('E1', 0, 0,
                name: 'Main Entrance', outdoor: 'O1', active: entranceActive),
            _node('H1', 100, 0, name: 'Hall'),
            _node('S1', 200, 0,
                name: 'Stairs A', label: 'Stairs', stairGroup: 'A'),
            _node('R101', 100, 100, name: 'Room 101', room: 101),
            _node('X1', 100, -100, name: 'Corner'),
          ],
        ),
        (
          plan: floor2,
          nodes: [
            _node('S2', 200, 0,
                name: 'Stairs A', label: 'Stairs', stairGroup: 'A'),
            _node('H2', 100, 0, name: 'Hall 2'),
            _node('R201', 100, 100, name: 'Room 201', room: 201),
          ],
        ),
      ],
      edgesByPlanId: {
        firstFloor.id: [
          _edge('E1', 'H1'),
          _edge('H1', 'S1'),
          _edge('H1', 'R101'),
          _edge('H1', 'X1'),
        ],
        floor2.id: [_edge('S2', 'H2'), _edge('H2', 'R201')],
      },
      outdoorNodes: const [
        OutdoorNodeModel(
            id: 'O1',
            lat: 7.0665,
            lng: 125.5945,
            buildingId: qrBuildingId,
            isEntrance: true,
            indoorNodeId: 'E1'),
        OutdoorNodeModel(
            id: 'O3',
            lat: 7.0666,
            lng: 125.5946,
            name: 'Side Door',
            buildingId: qrBuildingId,
            isEntrance: true),
      ],
    );
