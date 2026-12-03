import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/core/config/app_config.dart';
import 'package:um_ar_mobile_app/data/models/indoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';

import 'support/unity_fakes.dart';

/// TEMPORARY developer option: indoor AR from any node (kAllowTestStartNode).
void main() {
  List<String> ids(List<TestStartNode> list) =>
      [for (final e in list) e.node.id];

  test('the flag is off in release builds (kDebugMode)', () {
    // Tests run in debug mode; release builds compile it to false.
    expect(kAllowTestStartNode, isTrue);
  });

  group('testStartNodes', () {
    test('floor 1 only when the destination is on floor 1, sorted', () {
      final list = testStartNodes(
          data: qrBuilding(),
          buildingId: qrBuildingId,
          destinationType: 'room',
          destinationId: '101');
      // Corner, Hall, Main Entrance, Room 101, Stairs A (name wins).
      expect(ids(list), ['X1', 'H1', 'E1', 'R101', 'S1']);
      expect(testStartNodeTitle(list.last.node), 'Stairs A (…S1)');
    });

    test('adds the destination floor', () {
      final list = testStartNodes(
          data: qrBuilding(),
          buildingId: qrBuildingId,
          destinationType: 'room',
          destinationId: '201');
      expect(ids(list).toSet(),
          {'X1', 'H1', 'E1', 'R101', 'S1', 'S2', 'H2', 'R201'});
      // Same name "Stairs A": then by id.
      expect(ids(list).indexOf('S1') < ids(list).indexOf('S2'), isTrue);
    });

    test('inactive nodes are left out', () {
      final list = testStartNodes(
          data: qrBuilding(entranceActive: false),
          buildingId: qrBuildingId,
          destinationType: 'room',
          destinationId: '101');
      expect(ids(list), isNot(contains('E1')));
    });
  });

  group('title and search', () {
    const long = IndoorNodeModel(
        id: '7f3c2a10-aaaa-bbbb-cccc-00000362787',
        x: 0,
        y: 0,
        label: 'entrance',
        name: 'First Entrance');

    test('name first, else label, + last 6 of the id', () {
      expect(testStartNodeTitle(long), 'First Entrance (…362787)');
      const labelOnly =
          IndoorNodeModel(id: 'abc453380', x: 0, y: 0, label: 'Hallway');
      expect(testStartNodeTitle(labelOnly), 'Hallway (…453380)');
      const blankName = IndoorNodeModel(
          id: 'N1', x: 0, y: 0, name: '  ', label: 'pathway');
      expect(testStartNodeTitle(blankName), 'pathway (…N1)');
    });

    test('matches the name, the label and the full id, any case', () {
      expect(testStartNodeMatches(long, 'first entr'), isTrue); // name
      expect(testStartNodeMatches(long, 'ENTRANCE'), isTrue);
      // The label "entrance" isn't shown, yet still matches.
      const hiddenLabel = IndoorNodeModel(
          id: 'Q9', x: 0, y: 0, name: 'Lobby', label: 'pathway');
      expect(testStartNodeTitle(hiddenLabel), 'Lobby (…Q9)');
      expect(testStartNodeMatches(hiddenLabel, 'pathway'), isTrue);
      expect(testStartNodeMatches(long, '7F3C2A10-aaaa-bbbb-cccc-00000362787'),
          isTrue); // full id
      expect(testStartNodeMatches(long, 'bbbb-cccc'), isTrue);
      expect(testStartNodeMatches(long, ''), isTrue);
      expect(testStartNodeMatches(long, 'stairs'), isFalse);
    });
  });

  group('planTestStartIndoorRoute', () {
    test('starts at the chosen node, same floor', () {
      final r = planTestStartIndoorRoute(
        buildingId: qrBuildingId,
        startNodeId: 'X1',
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '101',
        destinationName: 'Room 101',
      );
      expect(r.problem, isNull);
      expect([for (final n in r.route!.nodes) n.id], ['X1', 'H1', 'R101']);
      expect(r.route!.floor, 1);
      expect(r.startName, 'Corner (…X1)');
    });

    test('a start on the destination floor (floor 2)', () {
      final r = planTestStartIndoorRoute(
        buildingId: qrBuildingId,
        startNodeId: 'S2',
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '201',
        destinationName: 'Room 201',
      );
      expect([for (final n in r.route!.nodes) n.id], ['S2', 'H2', 'R201']);
      expect(r.route!.floor, 2);
    });

    test('over the stairs to another floor', () {
      final r = planTestStartIndoorRoute(
        buildingId: qrBuildingId,
        startNodeId: 'X1',
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '201',
        destinationName: 'Room 201',
      );
      expect([for (final n in r.route!.nodes) n.id],
          ['X1', 'H1', 'S1', 'S2', 'H2', 'R201']);
    });

    test('uses real_length_m like the entrance route', () {
      final base = qrBuilding();
      final data = IndoorBuildingData(
        floors: base.floors,
        outdoorNodes: base.outdoorNodes,
        edgesByPlanId: {
          ...base.edgesByPlanId,
          floor1.id: [
            for (final e in base.edgesByPlanId[floor1.id]!)
              e.id == 'H1-X1'
                  ? IndoorEdgeModel(
                      id: e.id,
                      fromNode: e.fromNode,
                      toNode: e.toNode,
                      weight: 0,
                      realLengthM: 9)
                  : e,
          ],
        },
      );
      final r = planTestStartIndoorRoute(
        buildingId: qrBuildingId,
        startNodeId: 'X1',
        data: data,
        destinationType: 'room',
        destinationId: '101',
        destinationName: 'Room 101',
      );
      final n = r.route!.nodes;
      // X1 → H1 is 100 px straight down (y), measured 9 m.
      expect(n[1].ym - n[0].ym, closeTo(9, 1e-9));
    });

    test('an unknown or inactive node is refused', () {
      for (final (id, data) in [
        ('nope', qrBuilding()),
        ('E1', qrBuilding(entranceActive: false)),
      ]) {
        final r = planTestStartIndoorRoute(
          buildingId: qrBuildingId,
          startNodeId: id,
          data: data,
          destinationType: 'room',
          destinationId: '101',
          destinationName: 'Room 101',
        );
        expect(r.route, isNull);
      }
    });
  });
}
