import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/domain/services/indoor_steps.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';

import 'support/unity_fakes.dart';

void main() {
  group('turns', () {
    test('straight, left, right and u-turn on a floor plan (y down)', () {
      // Walking east from (0,0) to (100,0), then on to c.
      const a = Offset(0, 0), b = Offset(100, 0);
      String turn(Offset c) =>
          pixelDirection(pixelBearing(a, b), pixelBearing(b, c));
      expect(turn(const Offset(200, 0)), 'straight');
      expect(turn(const Offset(100, 100)), 'right'); // y grows downward
      expect(turn(const Offset(100, -100)), 'left');
      expect(turn(const Offset(0, 0)), 'uturn');
    });
  });

  group('indoorStepCount (the 2D indoor rule)', () {
    test('fewer than two points: no steps', () {
      expect(indoorStepCount(const []), 0);
      expect(indoorStepCount(const [Offset(1, 1)]), 0);
    });

    test('one straight walk is one step', () {
      expect(indoorStepCount(const [Offset(0, 0), Offset(100, 0)]), 1);
      expect(
          indoorStepCount(
              const [Offset(0, 0), Offset(50, 0), Offset(100, 0)]),
          1);
    });

    test('each turn starts a new step', () {
      expect(
          indoorStepCount(
              const [Offset(0, 0), Offset(100, 0), Offset(100, 100)]),
          2);
      expect(
          indoorStepCount(const [
            Offset(0, 0),
            Offset(100, 0),
            Offset(100, 100),
            Offset(200, 100),
          ]),
          3);
    });

    test('a long straight walk is cut every 200 px', () {
      expect(
          indoorStepCount(const [
            Offset(0, 0),
            Offset(150, 0),
            Offset(300, 0),
            Offset(450, 0),
          ]),
          2);
    });

    test('the 2D indoor screen uses these same rules', () {
      final screen = File(
              'lib/presentation/screens/navigation/multi_phase_nav_screen.dart')
          .readAsStringSync();
      expect(screen, contains("import '../../../domain/services/indoor_steps.dart';"));
      expect(screen, contains('pixelDirection(b1, b2)'));
      expect(screen, contains('segmentDist > indoorMaxStepPixels'));
      expect(screen, isNot(contains('_pixelDirection')));
      expect(screen, isNot(contains('_pixelBearing')));
    });
  });

  group('indoorRouteStats', () {
    test('metres from xm / ym, steps per floor leg', () {
      final route = planEntranceIndoorRoute(
        qr: parseEntranceQr('UM_AR://5/entrance/E1')!,
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '201',
        destinationName: 'Room 201',
      ).route!;

      final stats = indoorRouteStats(route);

      // Floor 1, 0.04 m/px: E1 → H1 → S1 = 200 px = 8 m, one straight step.
      // Floor 2, 0.05 m/px: S2 → H2 → R201 = 200 px = 10 m, a turn: 2 steps.
      // The stairs add nothing.
      expect(stats.meters, closeTo(18, 1e-9));
      expect(stats.steps, 3);
    });

    test('same floor', () {
      final route = planEntranceIndoorRoute(
        qr: parseEntranceQr('UM_AR://5/entrance/E1')!,
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '101',
        destinationName: 'Room 101',
      ).route!;

      final stats = indoorRouteStats(route);

      // E1 → H1 → R101: 100 px + 100 px at 0.04 = 8 m; a turn at H1.
      expect(stats.meters, closeTo(8, 1e-9));
      expect(stats.steps, 2);
    });
  });
}
