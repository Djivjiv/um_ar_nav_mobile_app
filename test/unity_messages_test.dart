import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/domain/models/ar_messages.dart';

void main() {
  group('Flutter → Unity JSON', () {
    test('indoor_route', () {
      const m = ARIndoorRouteMessage(
        building: '5',
        floor: 1,
        metersPerPixel: 0.05,
        floorScaleCalibrated: true,
        destinationName: 'Room 201',
        arriveRadiusMeters: 3.0,
        nodes: [
          ARIndoorNode(
              id: 'S1',
              x: 20,
              y: 30,
              xm: 1.0,
              ym: 1.5,
              floor: 1,
              label: 'Stairs',
              stairGroup: 'A'),
        ],
      );
      final json = jsonDecode(m.toJsonString()) as Map<String, dynamic>;
      expect(json, {
        'type': 'indoor_route',
        'building': '5',
        'floor': 1,
        'metersPerPixel': 0.05,
        'floorScaleCalibrated': true,
        'destinationName': 'Room 201',
        'arriveRadiusMeters': 3.0,
        'nodes': [
          {
            'id': 'S1',
            'x': 20,
            'y': 30,
            'xm': 1.0,
            'ym': 1.5,
            'floor': 1,
            'label': 'Stairs',
            'stairGroup': 'A',
          },
        ],
      });
      // The field order Unity sees.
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
      expect((json['nodes'] as List).single.keys,
          ['id', 'x', 'y', 'xm', 'ym', 'floor', 'label', 'stairGroup']);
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

    test('exit parses, from Unity or as the bridge event', () {
      expect(parseARIncomingMessage('{"type":"exit"}'), isA<ARExitMessage>());
      expect(parseARIncoming({'event': 'exit', 'type': 'exit'}),
          isA<ARExitMessage>());
      expect(const ARExitMessage().type, 'exit');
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
}
