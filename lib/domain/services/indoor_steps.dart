import 'dart:math' as math;
import 'dart:ui' show Offset;

import '../models/ar_messages.dart';

/// Indoor turn-by-turn step rules, shared by the 2D indoor screen and the
/// AR trip log so both count `total_steps` (the error-rate denominator) the
/// same way.

/// Bearing from [from] to [to] on a floor plan, in degrees (pixel y down).
double pixelBearing(Offset from, Offset to) =>
    math.atan2(to.dy - from.dy, to.dx - from.dx) * 180 / math.pi;

/// The turn between two bearings: `straight`, `slight_left` / `_right`,
/// `left` / `right`, `sharp_left` / `_right` or `uturn`.
String pixelDirection(double b1, double b2) {
  var diff = b2 - b1;
  while (diff > 180) {
    diff -= 360;
  }
  while (diff < -180) {
    diff += 360;
  }
  if (diff.abs() < 20) return 'straight';
  if (diff.abs() > 150) return 'uturn';
  if (diff > 90) return 'sharp_right';
  if (diff > 30) return 'right';
  if (diff > 20) return 'slight_right';
  if (diff < -90) return 'sharp_left';
  if (diff < -30) return 'left';
  if (diff < -20) return 'slight_left';
  return 'straight';
}

/// A new step starts after this many pixels of straight walking.
const double indoorMaxStepPixels = 200;

/// How many turn-by-turn steps the 2D indoor screen shows for one floor's
/// [points]: a step ends at each turn, after [indoorMaxStepPixels] of
/// straight walking, and at the last point. Same rule as
/// `_generateIndoorInstructions` in `multi_phase_nav_screen.dart`.
int indoorStepCount(List<Offset> points) {
  if (points.length < 2) return 0;
  var steps = 0;
  var segmentDist = 0.0;
  var currentDir = 'straight';
  for (var i = 1; i < points.length; i++) {
    segmentDist += (points[i] - points[i - 1]).distance;
    final isLast = i == points.length - 1;
    final newDir = isLast
        ? 'arrive'
        : pixelDirection(pixelBearing(points[i - 1], points[i]),
            pixelBearing(points[i], points[i + 1]));
    final dirChanged = newDir != 'straight' && newDir != currentDir;
    if (dirChanged || segmentDist > indoorMaxStepPixels || isLast) {
      steps++;
      segmentDist = 0;
      currentDir = newDir;
    }
  }
  return steps;
}

/// Walking length (metres, from each node's `xm` / `ym`) and turn-by-turn
/// step count of an indoor AR route. Each floor is its own leg, as in 2D;
/// the stairs between floors add neither metres nor a step.
({double meters, int steps}) indoorRouteStats(ARIndoorRouteMessage route) {
  final legs = <List<ARIndoorNode>>[];
  for (final n in route.nodes) {
    if (legs.isEmpty || legs.last.last.floor != n.floor) {
      legs.add([n]);
    } else {
      legs.last.add(n);
    }
  }
  var meters = 0.0;
  var steps = 0;
  for (final leg in legs) {
    for (var i = 1; i < leg.length; i++) {
      meters += (Offset(leg[i].xm, leg[i].ym) -
              Offset(leg[i - 1].xm, leg[i - 1].ym))
          .distance;
    }
    steps += indoorStepCount([for (final n in leg) Offset(n.x, n.y)]);
  }
  return (meters: meters, steps: steps);
}
