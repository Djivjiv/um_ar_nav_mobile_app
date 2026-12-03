import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/domain/models/ar_messages.dart';
import 'package:um_ar_mobile_app/domain/services/dijkstra_service.dart';
import 'package:um_ar_mobile_app/domain/services/indoor_steps.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';

// Floor 1 at 0.05 m/px, floor 2 at 0.04 m/px.
const f1 = FloorPlanModel(
    id: 1, buildingId: 9, floorNumber: 1, metersPerPixel: 0.05);
const f2 = FloorPlanModel(
    id: 2, buildingId: 9, floorNumber: 2, metersPerPixel: 0.04);

IndoorNodeModel node(String id, double x, double y, {String? stairs}) =>
    IndoorNodeModel(id: id, x: x, y: y, stairGroup: stairs);

IndoorEdgeModel edge(String a, String b, {double? real, bool active = true}) =>
    IndoorEdgeModel(
        id: '$a-$b',
        fromNode: a,
        toNode: b,
        weight: 0,
        realLengthM: real,
        isActive: active);

// A(0,0) → B(100,0) → C(100,100): 5 m + 5 m at 0.05 m/px, unmeasured.
final a = node('A', 0, 0);
final b = node('B', 100, 0);
final c = node('C', 100, 100);

ChainedRouteMetres chain(List<IndoorEdgeModel> edges) =>
    chainRouteMetres([(plan: f1, path: [a, b, c])], {f1.id: edges});

void expectAt(({double xm, double ym}) p, double xm, double ym) {
  expect(p.xm, closeTo(xm, 1e-9));
  expect(p.ym, closeTo(ym, 1e-9));
}

void main() {
  group('IndoorEdgeModel.realLengthM', () {
    test('reads a number or a numeric string', () {
      expect(IndoorEdgeModel.fromMap({'real_length_m': 7.5}).realLengthM, 7.5);
      expect(IndoorEdgeModel.fromMap({'real_length_m': 8}).realLengthM, 8.0);
      expect(
          IndoorEdgeModel.fromMap({'real_length_m': '6.25'}).realLengthM, 6.25);
    });

    test('null, zero, negative or junk is not measured', () {
      for (final v in [null, 0, -2, 'abc']) {
        expect(IndoorEdgeModel.fromMap({'real_length_m': v}).realLengthM,
            isNull,
            reason: '$v');
      }
    });

    test('an old cached row without the column still loads', () {
      // As the offline cache stores rows: JSON, saved before the column.
      final saved = jsonEncode([
        {
          'id': 'e1',
          'from_node': 'A',
          'to_node': 'B',
          'floor_plan_id': 1,
          'weight': 100,
          'is_two_way': true,
        },
      ]);
      final rows = (jsonDecode(saved) as List).cast<Map<String, dynamic>>();
      final e = IndoorEdgeModel.fromMap(rows.single);
      expect(e.realLengthM, isNull);
      expect(e.weight, 100);
      expect(e.fromNode, 'A');
    });

    test('a newer cached row keeps its length through JSON', () {
      final row = jsonDecode(jsonEncode({
        'id': 'e1',
        'from_node': 'A',
        'to_node': 'B',
        'real_length_m': 12.4,
      })) as Map<String, dynamic>;
      expect(IndoorEdgeModel.fromMap(row).realLengthM, 12.4);
    });
  });

  group('chainRouteMetres', () {
    test('unmeasured edges: exactly pixels × scale, as before', () {
      final r = chain([edge('A', 'B'), edge('B', 'C')]);
      for (final (i, n) in [a, b, c].indexed) {
        expect(r.positions[i].xm, n.x * 0.05);
        expect(r.positions[i].ym, n.y * 0.05);
      }
      expect(r.measuredEdges, 0);
      expect(r.edges, 2);
    });

    test('a measured edge moves the next node and everything after', () {
      // A-B measured at 8 m instead of the map's 5 m.
      final r = chain([edge('A', 'B', real: 8), edge('B', 'C')]);
      expectAt(r.positions[0], 0, 0);
      expectAt(r.positions[1], 8, 0);
      expectAt(r.positions[2], 8, 5);
      expect(r.measuredEdges, 1);
    });

    test('mixed route: only the measured step changes length', () {
      final r = chain([edge('A', 'B'), edge('B', 'C', real: 3)]);
      expectAt(r.positions[1], 5, 0);
      expectAt(r.positions[2], 5, 3);
      expect(r.measuredEdges, 1);
      expect(r.edges, 2);
    });

    test('keeps the pixel direction of a diagonal step', () {
      final d = node('D', 30, 40); // a 3-4-5 direction
      final r = chainRouteMetres([
        (plan: f1, path: [a, d])
      ], {
        f1.id: [edge('A', 'D', real: 10)]
      });
      expectAt(r.positions[1], 6, 8);
    });

    test('an edge stored the other way round still counts', () {
      final r = chain([edge('B', 'A', real: 8), edge('C', 'B')]);
      expectAt(r.positions[1], 8, 0);
    });

    test('an inactive edge does not count', () {
      final r = chain([edge('A', 'B', real: 8, active: false), edge('B', 'C')]);
      expectAt(r.positions[1], 5, 0);
      expect(r.measuredEdges, 0);
    });

    test('nodes on the same pixel stay put', () {
      final b2 = node('B2', 100, 0);
      final r = chainRouteMetres([
        (plan: f1, path: [a, b, b2])
      ], {
        f1.id: [edge('A', 'B'), edge('B', 'B2', real: 2)]
      });
      expectAt(r.positions[2], 5, 0);
    });

    test('a new floor starts at the stair node of the floor before', () {
      final s1 = node('S1', 100, 0, stairs: 'A');
      final s2 = node('S2', 300, 200, stairs: 'A');
      final r2 = node('R2', 300, 300);
      final r = chainRouteMetres([
        (plan: f1, path: [a, s1]),
        (plan: f2, path: [s2, r2]),
      ], {
        f1.id: [edge('A', 'S1', real: 12)],
        f2.id: [edge('S2', 'R2')],
      });
      expectAt(r.positions[1], 12, 0); // S1, measured
      expectAt(r.positions[2], 12, 0); // S2 on top of S1
      expectAt(r.positions[3], 12, 4); // 100 px at floor 2's 0.04 m/px
      // The stairs are not a same-floor step.
      expect(r.edges, 2);
      expect(r.measuredEdges, 1);
    });
  });

  group('buildIndoorRouteMessage', () {
    ARIndoorRouteMessage routeFor(List<IndoorEdgeModel> edges) =>
        buildIndoorRouteMessage(
          building: '9',
          legs: [(plan: f1, path: [a, b, c])],
          edgesByPlanId: {f1.id: edges},
          destinationName: 'Room C',
        );

    test('a measured edge changes the metre distance', () {
      final plain = routeFor([edge('A', 'B'), edge('B', 'C')]);
      final measured =
          routeFor([edge('A', 'B', real: 8), edge('B', 'C')]);
      expect(indoorRouteStats(plain).meters, closeTo(10, 1e-9));
      expect(indoorRouteStats(measured).meters, closeTo(13, 1e-9));
    });

    test('the JSON shape is unchanged', () {
      final json =
          routeFor([edge('A', 'B', real: 8)]).toJson();
      expect(json.keys, [
        'type',
        'building',
        'floor',
        'metersPerPixel',
        'floorScaleCalibrated',
        'destinationName',
        'arriveRadiusMeters',
        'nodes',
      ]);
      expect(json['type'], 'indoor_route');
      expect(json['metersPerPixel'], 0.05);
      final nodes = (json['nodes'] as List).cast<Map<String, dynamic>>();
      expect(nodes, hasLength(3));
      for (final n in nodes) {
        expect(n.keys,
            ['id', 'x', 'y', 'xm', 'ym', 'floor', 'label', 'stairGroup']);
      }
      // x / y stay pixels; xm / ym carry the measured length.
      expect(nodes[1]['x'], 100);
      expect(nodes[1]['xm'], closeTo(8, 1e-9));
    });

    test('logs one summary line', () {
      final lines = <String?>[];
      final original = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => lines.add(m);
      addTearDown(() => debugPrint = original);
      routeFor([edge('A', 'B', real: 8), edge('B', 'C')]);
      expect(lines, ['Indoor route nodes=3 measured=1 of 2 edges']);
    });
  });

  group('Dijkstra with real lengths', () {
    test('indoorEdgeWeight: real length in pixels at the floor scale', () {
      final e = edge('A', 'B', real: 8);
      expect(DijkstraService.indoorEdgeWeight(e, a, b, metersPerPixel: 0.05),
          closeTo(160, 1e-9));
    });

    test('falls back to the stored weight, then the pixel gap', () {
      const weighted = IndoorEdgeModel(
          id: 'w', fromNode: 'A', toNode: 'B', weight: 90);
      expect(
          DijkstraService.indoorEdgeWeight(weighted, a, b,
              metersPerPixel: 0.05),
          90);
      expect(
          DijkstraService.indoorEdgeWeight(edge('A', 'B'), a, b,
              metersPerPixel: 0.05),
          100);
    });

    test('without a scale, a measured edge keeps its old weight', () {
      expect(DijkstraService.indoorEdgeWeight(edge('A', 'B', real: 8), a, b),
          100);
    });

    // A-C is 141 px straight; A-B-C is 200 px round.
    final edges = [edge('A', 'B'), edge('B', 'C'), edge('A', 'C')];
    String? prevOfC(List<IndoorEdgeModel> e, {double? mpp}) =>
        DijkstraService.indoorDistances(
                nodes: [a, b, c], edges: e, fromId: 'A', metersPerPixel: mpp)!
            .prev['C'];

    test('unmeasured: the straight edge wins, as before', () {
      expect(prevOfC(edges, mpp: 0.05), 'A');
      expect(prevOfC(edges), 'A');
    });

    test('a long measured edge makes the route go round', () {
      final longDirect = [
        edge('A', 'B'),
        edge('B', 'C'),
        edge('A', 'C', real: 50), // 1000 px at 0.05
      ];
      expect(prevOfC(longDirect, mpp: 0.05), 'B');
      final path = DijkstraService.findIndoorPath(
          startNodeId: 'A',
          endNodeId: 'C',
          nodes: [a, b, c],
          edges: longDirect,
          metersPerPixel: 0.05);
      expect(path!.nodeIds, ['A', 'B', 'C']);
    });
  });
}
