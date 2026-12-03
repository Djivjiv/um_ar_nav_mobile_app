import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import 'ar_messages.dart';

/// The measured staircases indoor AR knows, keyed by the `_up` node id (the
/// foot of the stairs on the lower floor). Bundled as JSON under
/// `assets/stairs/`, so it works offline and needs no database table.
///
/// One entry:
/// ```json
/// "n1791108967311": {
///   "name": "BE_1stStairs_F1-F2", "downNodeId": "n1791110074617",
///   "floorHeightCm": 500, "flightWidthCm": 172, "gapCm": 121,
///   "leg1Heading": "east",
///   "legs": [
///     {"steps": 13, "treadCm": 30, "riserCm": 17.9, "turn": "left",
///      "landingDepthCm": 209, "landingWidthCm": 170},
///     {"steps": 7, "treadCm": 30, "riserCm": 17.9, "turn": "arrive"}
///   ]
/// }
/// ```
/// `leg1Heading` is a map direction: `east` = +x (right), `north` = −y (up
/// on the plan, whose y axis points down). Turns are as seen walking. The
/// `_up` node is at the first step and the `_down` node at the last one.
class StairsCatalog {
  final Map<String, ARStairs> byUpNodeId;

  const StairsCatalog(this.byUpNodeId);

  static const StairsCatalog empty = StairsCatalog({});

  bool get isEmpty => byUpNodeId.isEmpty;

  /// The staircase climbed from [fromNodeId] (last node on the lower floor)
  /// to [toNodeId] (first node on the upper floor), or null when that pair
  /// isn't a known staircase.
  ARStairs? goingUp(String fromNodeId, String toNodeId) {
    final s = byUpNodeId[fromNodeId];
    return s != null && s.downNodeId == toNodeId ? s : null;
  }

  /// Every valid entry of [jsonText]s merged (a later file wins on the same
  /// key). An invalid entry is skipped with a log line, never thrown.
  static StairsCatalog parse(Iterable<String> jsonTexts) {
    final out = <String, ARStairs>{};
    for (final text in jsonTexts) {
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } catch (e) {
        debugPrint('Stairs: bad JSON ($e)');
        continue;
      }
      if (decoded is! Map<String, dynamic>) continue;
      decoded.forEach((upId, raw) {
        final s = raw is Map<String, dynamic> ? _stairs(upId, raw) : null;
        if (s == null) {
          debugPrint('Stairs: skipped invalid entry $upId');
        } else {
          out[upId] = s;
        }
      });
    }
    return StairsCatalog(out);
  }

  static double? _num(Object? v) {
    if (v is! num) return null;
    final d = v.toDouble();
    return d.isFinite ? d : null;
  }

  static ARStairs? _stairs(String upId, Map<String, dynamic> j) {
    final down = j['downNodeId'];
    final height = _num(j['floorHeightCm']);
    final heading = j['leg1Heading'];
    final rawLegs = j['legs'];
    if (upId.isEmpty || down is! String || down.isEmpty) return null;
    if (height == null || height <= 0) return null;
    if (heading is! String || !ARStairs.headings.contains(heading)) {
      return null;
    }
    if (rawLegs is! List || rawLegs.isEmpty) return null;

    final legs = <ARStairLeg>[];
    for (var i = 0; i < rawLegs.length; i++) {
      final l = rawLegs[i];
      if (l is! Map<String, dynamic>) return null;
      final steps = l['steps'];
      final tread = _num(l['treadCm']);
      final turn = l['turn'];
      final isLast = i == rawLegs.length - 1;
      if (steps is! int || steps <= 0) return null;
      if (tread == null || tread <= 0) return null;
      if (turn is! String || !ARStairLeg.turns.contains(turn)) return null;
      // Only the last flight arrives, and it must.
      if ((turn == 'arrive') != isLast) return null;
      final depth = _num(l['landingDepthCm']);
      if (!isLast && (depth == null || depth < 0)) return null;
      legs.add(ARStairLeg(
        steps: steps,
        treadCm: tread,
        riserCm: _num(l['riserCm']) ?? height / steps,
        turn: turn,
        landingDepthCm: depth,
        landingWidthCm: _num(l['landingWidthCm']),
      ));
    }
    final needsGap = legs.any((l) => l.turn.startsWith('uturn'));
    final width = _num(j['flightWidthCm']) ?? 0;
    final gap = _num(j['gapCm']) ?? 0;
    if (needsGap && width + gap <= 0) return null;

    return ARStairs(
      upNodeId: upId,
      downNodeId: down,
      name: (j['name'] as Object?)?.toString() ?? upId,
      floorHeightCm: height,
      flightWidthCm: width,
      gapCm: gap,
      leg1Heading: heading,
      legs: legs,
    );
  }
}
