import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/core/utils/indoor_entrance.dart';
import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';

import 'support/unity_fakes.dart';

QrIndoorRoute plan(
  String code, {
  IndoorBuildingData? data,
  String? type = 'room',
  String? id = '101',
  String name = 'Room 101',
}) =>
    planEntranceIndoorRoute(
      qr: parseEntranceQr(code)!,
      data: data ?? qrBuilding(),
      destinationType: type,
      destinationId: id,
      destinationName: name,
    );

void main() {
  group('parseEntranceQr', () {
    test('reads building and node', () {
      final qr = parseEntranceQr('UM_AR://5/entrance/E1')!;
      expect(qr.buildingId, 5);
      expect(qr.nodeId, 'E1');
    });

    test('surrounding whitespace is ignored; uuids are node ids', () {
      final qr = parseEntranceQr(
          ' UM_AR://12/entrance/3f2b8c1e-9d4a-4c2b-8e1f-0a1b2c3d4e5f\n')!;
      expect(qr.buildingId, 12);
      expect(qr.nodeId, '3f2b8c1e-9d4a-4c2b-8e1f-0a1b2c3d4e5f');
    });

    for (final bad in [
      null,
      '',
      'um_ar://5/entrance/E1',
      'UM_AR://5/room/E1',
      'UM_AR://abc/entrance/E1',
      'UM_AR://0/entrance/E1',
      'UM_AR://-5/entrance/E1',
      'UM_AR://5/entrance/',
      'UM_AR://5/entrance/E1/extra',
      'UM_AR://5/entrance/E1?next=R1',
      "UM_AR://5/entrance/E1' OR '1'='1",
      'UM_AR://5/entrance/../E1',
      'https://example.com/UM_AR://5/entrance/E1',
      'UM_AR://5/entrance/${'a' * 129}',
    ]) {
      test('rejects ${bad == null ? 'null' : '"$bad"'}', () {
        expect(parseEntranceQr(bad), isNull);
      });
    }
  });

  group('planEntranceIndoorRoute', () {
    test('same floor: entrance → room, with the floor scale', () {
      final r = plan('UM_AR://5/entrance/E1');

      expect(r.problem, isNull);
      expect(r.entrance!.name, 'Main Entrance');
      final route = r.route!;
      expect([for (final n in route.nodes) n.id], ['E1', 'H1', 'R101']);
      expect(route.building, '5');
      expect(route.floor, 1);
      expect(route.metersPerPixel, 0.04);
      expect(route.floorScaleCalibrated, isTrue);
      expect(route.nodes.last.label, 'Room 101');
      expect(route.nodes.first.x, 0);
      expect(route.nodes[1].x, 100);
    });

    test('the code may name the paired outdoor node instead', () {
      final r = plan('UM_AR://5/entrance/O1');
      expect([for (final n in r.route!.nodes) n.id], ['E1', 'H1', 'R101']);
    });

    test('another floor goes over one stairs group', () {
      final r = plan('UM_AR://5/entrance/E1', id: '201', name: 'Room 201');

      final route = r.route!;
      expect([for (final n in route.nodes) n.id],
          ['E1', 'H1', 'S1', 'S2', 'H2', 'R201']);
      expect([for (final n in route.nodes) n.floor], [1, 1, 1, 2, 2, 2]);
      expect(route.nodes[2].stairGroup, 'A');
      expect(route.nodes[3].stairGroup, 'A');
      expect(route.nodes[0].stairGroup, '');
      expect(route.floor, 1);
      // Floor 2 has no scale: the whole route is "about".
      expect(route.floorScaleCalibrated, isFalse);
    });

    test('an uncalibrated floor sends the default scale, flagged', () {
      const noScale = FloorPlanModel(
          id: 50, buildingId: qrBuildingId, floorNumber: 1);
      final r = plan('UM_AR://5/entrance/E1',
          data: qrBuilding(firstFloor: noScale));

      expect(r.route!.metersPerPixel, FloorPlanModel.defaultMetersPerPixel);
      expect(r.route!.floorScaleCalibrated, isFalse);
    });

    test('an unknown node', () {
      final r = plan('UM_AR://5/entrance/NOPE');
      expect(r.route, isNull);
      expect(r.problem, qrUnknownMessage);
    });

    test('a real node that is not an entrance', () {
      final r = plan('UM_AR://5/entrance/X1');
      expect(r.route, isNull);
      expect(r.problem, qrNotEntranceMessage);
    });

    test('a room node is not an entrance either', () {
      expect(plan('UM_AR://5/entrance/R101').problem, qrNotEntranceMessage);
    });

    test('an inactive entrance is never used', () {
      final r = plan('UM_AR://5/entrance/E1',
          data: qrBuilding(entranceActive: false));
      expect(r.route, isNull);
      expect(r.problem, qrNotEntranceMessage);
    });

    test('an entrance with no indoor node', () {
      final r = plan('UM_AR://5/entrance/O3');
      expect(r.route, isNull);
      expect(r.problem, entranceNotLinkedMessage('Side Door'));
    });

    test('a building with no indoor plan', () {
      final r = plan('UM_AR://5/entrance/E1',
          data: const IndoorBuildingData(
              floors: [], edgesByPlanId: {}, outdoorNodes: []));
      expect(r.route, isNull);
      expect(r.problem, noEntranceDataMessage);
    });

    test("another building's floors are never used", () {
      // The data holds building 5's floors; a code for building 6 that names
      // one of their nodes must not find an entrance through them.
      final r = planEntranceIndoorRoute(
        qr: parseEntranceQr('UM_AR://6/entrance/E1')!,
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '101',
        destinationName: 'Room 101',
      );
      expect(r.route, isNull);
      expect(r.problem, noEntranceDataMessage);
    });

    test('no room destination: the user is told where they are', () {
      final r = plan('UM_AR://5/entrance/E1', type: null, id: null);
      expect(r.route, isNull);
      expect(r.problem, qrAtEntranceMessage('Main Entrance'));
    });

    test('a building id is never matched against room links', () {
      final r = plan('UM_AR://5/entrance/E1', type: 'building', id: '101');
      expect(r.route, isNull);
      expect(r.problem, qrAtEntranceMessage('Main Entrance'));
    });

    test('a room that is not on the indoor map', () {
      final r = plan('UM_AR://5/entrance/E1', id: '999', name: 'Room 999');
      expect(r.problem, qrDestinationNotMappedMessage('Room 999'));
    });

    test('no edges: no path', () {
      final d = qrBuilding();
      final r = plan('UM_AR://5/entrance/E1',
          data: IndoorBuildingData(
              floors: d.floors, edgesByPlanId: {}, outdoorNodes: d.outdoorNodes));
      expect(r.problem, qrNoPathMessage);
    });

    test('no stairs on the room floor: no transport', () {
      final d = qrBuilding();
      final r = plan('UM_AR://5/entrance/E1',
          id: '201',
          name: 'Room 201',
          data: IndoorBuildingData(
            floors: [
              d.floors[0],
              (
                plan: d.floors[1].plan,
                nodes: [
                  for (final n in d.floors[1].nodes)
                    if (n.id != 'S2') n
                ],
              ),
            ],
            edgesByPlanId: d.edgesByPlanId,
            outdoorNodes: d.outdoorNodes,
          ));
      expect(r.problem, qrNoTransportMessage);
    });
  });
}
