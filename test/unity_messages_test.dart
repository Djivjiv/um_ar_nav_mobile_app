import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_ar_network_model.dart';
import 'package:um_ar_mobile_app/domain/models/ar_messages.dart';
import 'package:um_ar_mobile_app/domain/services/ar_network_routing.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';

void main() {
  group('Flutter → Unity JSON', () {
    test('route', () {
      const m = ARRouteMessage(
        nodes: [
          ARRouteNode(id: 'a', lat: 7.1, lng: 125.6),
          ARRouteNode(id: 'b', lat: 7.2, lng: 125.7, label: 'Library'),
        ],
        destinationName: 'Library',
        arriveRadiusMeters: 8,
      );
      expect(jsonDecode(m.toJsonString()), {
        'type': 'route',
        'nodes': [
          {'id': 'a', 'lat': 7.1, 'lng': 125.6, 'label': ''},
          {'id': 'b', 'lat': 7.2, 'lng': 125.7, 'label': 'Library'},
        ],
        'destinationName': 'Library',
        'arriveRadiusMeters': 8,
      });
    });

    test('indoor_route', () {
      const m = ARIndoorRouteMessage(
        building: '5',
        floor: 1,
        metersPerPixel: 0.05,
        floorScaleCalibrated: true,
        nodes: [
          ARIndoorNode(
              id: 'S1', x: 2, y: 3, floor: 1, label: 'Stairs', stairGroup: 'A'),
        ],
      );
      expect(jsonDecode(m.toJsonString()), {
        'type': 'indoor_route',
        'building': '5',
        'floor': 1,
        'metersPerPixel': 0.05,
        'floorScaleCalibrated': true,
        'nodes': [
          {
            'id': 'S1',
            'x': 2,
            'y': 3,
            'floor': 1,
            'label': 'Stairs',
            'stairGroup': 'A',
          },
        ],
      });
    });

    test('clear and realign', () {
      expect(const ARClearMessage().toJsonString(), '{"type":"clear"}');
      expect(const ARRealignMessage().toJsonString(), '{"type":"realign"}');
    });
  });

  group('Unity → Flutter', () {
    test('every message type parses', () {
      expect(parseARIncomingMessage('{"type":"ready"}'), isA<ARReadyMessage>());
      expect(parseARIncomingMessage('{"type":"arrived"}'),
          isA<ARArrivedMessage>());
      final status = parseARIncomingMessage(
              '{"type":"status","lat":7.1,"lng":125.6,"accuracy":4,"distance":12.5}')
          as ARStatusMessage;
      expect([status.lat, status.lng, status.accuracy, status.distance],
          [7.1, 125.6, 4.0, 12.5]);
      final qr = parseARIncomingMessage(
              '{"type":"qr_scanned","value":"UM_AR://5/entrance/E1"}')
          as ARQRScannedMessage;
      expect(qr.value, 'UM_AR://5/entrance/E1');
    });

    test('the bridge event name works as the type too', () {
      expect(parseARIncoming({'event': 'error', 'message': 'x'}),
          isA<ARErrorMessage>());
    });

    test('status fields that are not numbers are null, not a crash', () {
      final status = parseARIncoming({
        'type': 'status',
        'lat': '7.1',
        'distance': null,
      }) as ARStatusMessage;
      expect(status.lat, isNull);
      expect(status.distance, isNull);
    });

    test('unknown or malformed messages are null', () {
      expect(parseARIncomingMessage('{"type":"teleport"}'), isNull);
      expect(parseARIncomingMessage('not json'), isNull);
      expect(parseARIncomingMessage('[1,2]'), isNull);
    });
  });

  group('outdoor route message', () {
    const nodes = [
      OutdoorArNodeModel(id: 'n1', lat: 7.0660, lng: 125.5940, label: 'Gate'),
      OutdoorArNodeModel(id: 'n2', lat: 7.0662, lng: 125.5942),
      OutdoorArNodeModel(
          id: 'n3', lat: 7.0664, lng: 125.5944, buildingId: 9, label: ' '),
    ];
    const edges = [
      OutdoorArEdgeModel(id: 'e1', fromNode: 'n1', toNode: 'n2'),
      OutdoorArEdgeModel(id: 'e2', fromNode: 'n2', toNode: 'n3'),
    ];
    const routePoints = [LatLng(7.0660, 125.5940), LatLng(7.0664, 125.5944)];

    test('reuses the AR network nodes with lat and lng', () {
      final plan = planArRoute(
        nodes: nodes,
        edges: edges,
        fallbackRoutePoints: routePoints,
        destinationBuildingId: 9,
      );
      expect(plan.usedNetwork, isTrue);

      final m = buildOutdoorRouteMessage(
        plan: plan,
        networkNodes: nodes,
        routePoints: routePoints,
        destinationName: 'Library',
      );

      expect([for (final n in m.nodes) n.id], ['n1', 'n2', 'n3']);
      expect(m.nodes.first.label, 'Gate');
      expect(m.nodes.last.lat, 7.0664);
      expect(m.nodes.last.lng, 125.5944);
      // A blank label on the last node reads as the destination.
      expect(m.nodes.last.label, 'Library');
      expect(m.arriveRadiusMeters, 8);
    });

    test('with no network path, the route points with their graph ids', () {
      final plan = planArRoute(
        nodes: const [],
        edges: const [],
        fallbackRoutePoints: routePoints,
        destinationBuildingId: 9,
      );

      final m = buildOutdoorRouteMessage(
        plan: plan,
        networkNodes: const [],
        routePoints: routePoints,
        routeNodeIds: const ['gate', 'lib'],
        destinationName: 'Library',
        arriveRadiusMeters: 12,
      );

      expect([for (final n in m.nodes) n.id], ['gate', 'lib']);
      expect(m.nodes.last.label, 'Library');
      expect(m.arriveRadiusMeters, 12);
    });

    test('ids that do not line up with the points are not used', () {
      final plan = planArRoute(
          nodes: const [], edges: const [], fallbackRoutePoints: routePoints);
      final m = buildOutdoorRouteMessage(
        plan: plan,
        networkNodes: const [],
        routePoints: routePoints,
        routeNodeIds: const ['only-one'],
        destinationName: 'Library',
      );
      expect([for (final n in m.nodes) n.id], ['p0', 'p1']);
    });
  });
}
