import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/domain/models/stairs_catalog.dart';
import 'package:um_ar_mobile_app/domain/services/indoor_text_steps.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';

import 'support/unity_fakes.dart';

const beUp = 'n1791108967311';
const beDown = 'n1791110074617';

StairsCatalog beCatalog() => StairsCatalog.parse(
    [File('assets/stairs/be_stairs.json').readAsStringSync()]);

const _f1 = FloorPlanModel(id: 1, buildingId: 9, floorNumber: 1);
const _f2 = FloorPlanModel(id: 2, buildingId: 9, floorNumber: 2);

IndoorNodeModel _n(String id, double x, double y) =>
    IndoorNodeModel(id: id, buildingId: 9, x: x, y: y);

void main() {
  group('StairsCatalog', () {
    test('the bundled BE stairs parse with every field', () {
      final s = beCatalog().byUpNodeId[beUp]!;
      expect(s.name, 'BE_1stStairs_F1-F2');
      expect(s.downNodeId, beDown);
      expect(s.floorHeightCm, 500);
      expect(s.flightWidthCm, 172);
      expect(s.gapCm, 121);
      expect(s.leg1Heading, 'east');
      expect([for (final l in s.legs) l.steps], [13, 8, 7]);
      expect([for (final l in s.legs) l.turn], ['left', 'uturn_left', 'arrive']);
      expect(s.legs[0].landingDepthCm, 209);
      expect(s.legs[1].landingWidthCm, 465);
      expect(s.legs[2].landingDepthCm, isNull);
      expect(s.totalSteps, 28);
    });

    test('the bundled asset is listed in pubspec.yaml', () {
      expect(File('pubspec.yaml').readAsStringSync(),
          contains('- assets/stairs/'));
    });

    test('goingUp needs both the _up and the _down node', () {
      final c = beCatalog();
      expect(c.goingUp(beUp, beDown), isNotNull);
      expect(c.goingUp(beUp, 'other'), isNull);
      expect(c.goingUp(beDown, beUp), isNull);
    });

    test('an invalid entry is skipped, the rest kept', () {
      Map<String, dynamic> entry({String heading = 'east', List? legs}) => {
            'downNodeId': 'd',
            'floorHeightCm': 300,
            'flightWidthCm': 100,
            'gapCm': 20,
            'leg1Heading': heading,
            'legs': legs ??
                [
                  {'steps': 10, 'treadCm': 30, 'turn': 'arrive'},
                ],
          };
      final c = StairsCatalog.parse([
        jsonEncode({
          'ok': entry(),
          'badHeading': entry(heading: 'up'),
          'noArrive': entry(legs: [
            {'steps': 10, 'treadCm': 30, 'turn': 'left', 'landingDepthCm': 100},
          ]),
          'earlyArrive': entry(legs: [
            {'steps': 5, 'treadCm': 30, 'turn': 'arrive'},
            {'steps': 5, 'treadCm': 30, 'turn': 'arrive'},
          ]),
          'noLanding': entry(legs: [
            {'steps': 5, 'treadCm': 30, 'turn': 'left'},
            {'steps': 5, 'treadCm': 30, 'turn': 'arrive'},
          ]),
          'zeroSteps': entry(legs: [
            {'steps': 0, 'treadCm': 30, 'turn': 'arrive'},
          ]),
        }),
        'not json',
      ]);
      expect(c.byUpNodeId.keys, ['ok']);
      // No riser given: floor height spread over the steps.
      expect(c.byUpNodeId['ok']!.legs.single.riserCm, 30);
    });
  });

  group('indoor_route stairs', () {
    final up = _n(beUp, 100, 100);
    final down = _n(beDown, 100, 100);
    final twoFloors = [
      (plan: _f1, path: [_n('e', 0, 100), up]),
      (plan: _f2, path: [down, _n('r', 100, 0)]),
    ];

    Map<String, dynamic> json(List<IndoorRouteLeg> legs,
            [StairsCatalog? stairs]) =>
        jsonDecode(buildIndoorRouteMessage(
          building: '9',
          legs: legs,
          edgesByPlanId: const {},
          destinationName: 'Room',
          stairs: stairs ?? beCatalog(),
        ).toJsonString()) as Map<String, dynamic>;

    test('a route up the BE stairs carries their shape', () {
      final s = json(twoFloors)['stairs'] as Map<String, dynamic>;
      expect(s['upNodeId'], beUp);
      expect(s['downNodeId'], beDown);
      expect(s['name'], 'BE_1stStairs_F1-F2');
      expect(s['floorHeightCm'], 500);
      expect(s['flightWidthCm'], 172);
      expect(s['gapCm'], 121);
      expect(s['leg1Heading'], 'east');
      final legs = s['legs'] as List;
      expect(legs, hasLength(3));
      expect(legs[0], {
        'steps': 13,
        'treadCm': 30,
        'riserCm': 17.9,
        'turn': 'left',
        'landingDepthCm': 209,
        'landingWidthCm': 170,
      });
      // The arriving flight has no landing keys at all.
      expect(legs[2], {'steps': 7, 'treadCm': 30, 'riserCm': 17.9, 'turn': 'arrive'});
    });

    test('the nodes are unchanged by the stairs (Unity places the top)', () {
      final withStairs = json(twoFloors)['nodes'];
      final without = json(twoFloors, StairsCatalog.empty)['nodes'];
      expect(withStairs, without);
    });

    test('no stairs key on a single-floor route (backward compatible)', () {
      final m = json([
        (plan: _f1, path: [_n('e', 0, 100), up]),
      ]);
      expect(m.containsKey('stairs'), isFalse);
      expect(m.keys.toSet(), {
        'type',
        'building',
        'floor',
        'metersPerPixel',
        'floorScaleCalibrated',
        'destinationName',
        'arriveRadiusMeters',
        'nodes',
      });
    });

    test('no stairs key for unknown stairs, a wrong top node, or going down',
        () {
      expect(json(twoFloors, StairsCatalog.empty).containsKey('stairs'),
          isFalse);
      expect(
          json([
            (plan: _f1, path: [_n('e', 0, 100), up]),
            (plan: _f2, path: [_n('other', 100, 100), _n('r', 100, 0)]),
          ]).containsKey('stairs'),
          isFalse);
      expect(
          json([
            (plan: _f2, path: [_n('r', 100, 0), up]),
            (plan: _f1, path: [down, _n('e', 0, 100)]),
          ]).containsKey('stairs'),
          isFalse);
    });

    test('the planner passes the building data stairs through', () {
      final base = qrBuilding();
      final data = IndoorBuildingData(
        floors: base.floors,
        edgesByPlanId: base.edgesByPlanId,
        outdoorNodes: base.outdoorNodes,
        stairs: StairsCatalog.parse([
          jsonEncode({
            'S1': {
              'name': 'Stairs A',
              'downNodeId': 'S2',
              'floorHeightCm': 350,
              'leg1Heading': 'north',
              'legs': [
                {'steps': 20, 'treadCm': 28, 'turn': 'arrive'},
              ],
            },
          }),
        ]),
      );
      final upstairs = planEntranceIndoorRoute(
        qr: const EntranceQr(buildingId: qrBuildingId, nodeId: 'E1'),
        data: data,
        destinationId: '201',
        destinationType: 'room',
        destinationName: 'Room 201',
      );
      expect(upstairs.route?.stairs?.name, 'Stairs A');

      final sameFloor = planEntranceIndoorRoute(
        qr: const EntranceQr(buildingId: qrBuildingId, nodeId: 'E1'),
        data: data,
        destinationId: '101',
        destinationType: 'room',
        destinationName: 'Room 101',
      );
      expect(sameFloor.route, isNotNull);
      expect(sameFloor.route!.stairs, isNull);
    });
  });

  test('takeTransportStep says the way when both floors are known', () {
    expect(takeTransportStep('stairs', fromFloor: 1, toFloor: 2),
        'Take the stairs up to Floor 2');
    expect(takeTransportStep('stairs', fromFloor: 3, toFloor: 1),
        'Take the stairs down to Floor 1');
    expect(takeTransportStep('elevator', fromFloor: 1, toFloor: 4),
        'Take the elevator up to Floor 4');
    expect(takeTransportStep('stairs', toFloor: 2), 'Take the stairs to Floor 2');
  });
}
