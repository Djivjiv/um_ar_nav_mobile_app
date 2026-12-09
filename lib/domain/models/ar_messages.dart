import 'dart:convert';

/// Messages exchanged with the Unity AR player, as plain JSON.
///
/// Flutter → Unity: `UnityPlayer.UnitySendMessage("FlutterBridge",
/// "OnFlutterMessage", json)` (see `UnityBridge.kt`), one of
/// `indoor_route`, `clear` or `realign`. GPS-based outdoor AR was removed,
/// so the app never sends the outdoor `route` message (lat/lng nodes).
///
/// Unity → Flutter: Unity calls the static
/// `com.example.um_ar_mobile_app.UnityBridge.onUnityMessage(json)`, one of
/// `ready`, `status`, `arrived`, `qr_scanned` or `exit` (plus `error` from
/// the bridge itself).

/// Contract for every message sent Flutter → Unity.
abstract class AROutgoingMessage {
  const AROutgoingMessage();

  String get type;
  Map<String, dynamic> toJson();
  String toJsonString() => jsonEncode(toJson());
}

/// One indoor node: [x] / [y] in floor-plan pixels, [xm] / [ym] its place
/// in metres in the route's one shared frame, chained along the route by
/// `chainRouteMetres` (`unity_ar_route.dart`): each step moves along its
/// pixel direction by the edge's measured `real_length_m`, else by its
/// pixel length × this node's floor `meters_per_pixel`. A later floor starts
/// at the previous floor's stair node, so stairs line up.
class ARIndoorNode {
  final String id;
  final double x;
  final double y;

  /// Metres along the [x] axis in the route frame. With no measured edges on
  /// the start floor this is [x] × that floor's `meters_per_pixel`.
  final double xm;

  /// Metres along the [y] axis in the route frame.
  final double ym;
  final int floor;
  final String label;

  /// The staircase / elevator shared across floors; empty elsewhere.
  final String stairGroup;

  const ARIndoorNode({
    required this.id,
    required this.x,
    required this.y,
    required this.xm,
    required this.ym,
    required this.floor,
    this.label = '',
    this.stairGroup = '',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'x': x,
        'y': y,
        'xm': xm,
        'ym': ym,
        'floor': floor,
        'label': label,
        'stairGroup': stairGroup,
      };
}

/// One flight of a staircase, then what happens at its top: [turn] is
/// `left` / `right` (90° on a landing), `uturn_left` / `uturn_right`
/// (switchback landing) or `arrive` (the last flight). Lengths in cm.
class ARStairLeg {
  final int steps;
  final double treadCm;
  final double riserCm;
  final String turn;

  /// The landing after this flight; null on the `arrive` flight.
  final double? landingDepthCm;
  final double? landingWidthCm;

  const ARStairLeg({
    required this.steps,
    required this.treadCm,
    required this.riserCm,
    required this.turn,
    this.landingDepthCm,
    this.landingWidthCm,
  });

  static const turns = {'left', 'right', 'uturn_left', 'uturn_right', 'arrive'};

  Map<String, dynamic> toJson() => {
        'steps': steps,
        'treadCm': treadCm,
        'riserCm': riserCm,
        'turn': turn,
        'landingDepthCm': ?landingDepthCm,
        'landingWidthCm': ?landingWidthCm,
      };
}

/// The real shape of the staircase between [upNodeId] (its foot, on the
/// lower floor) and [downNodeId] (its head, on the upper floor), from
/// `assets/stairs/*.json`. Unity walks it as a polyline instead of a
/// straight ramp. [leg1Heading] is a map direction (`east` = +x right,
/// `north` = −y up on the plan); turns are as seen walking. Lengths in cm.
class ARStairs {
  final String upNodeId;
  final String downNodeId;
  final String name;
  final double floorHeightCm;
  final double flightWidthCm;
  final double gapCm;
  final String leg1Heading;
  final List<ARStairLeg> legs;

  const ARStairs({
    required this.upNodeId,
    required this.downNodeId,
    required this.name,
    required this.floorHeightCm,
    required this.flightWidthCm,
    required this.gapCm,
    required this.leg1Heading,
    required this.legs,
  });

  static const headings = {'east', 'west', 'north', 'south'};

  int get totalSteps => legs.fold(0, (a, l) => a + l.steps);

  Map<String, dynamic> toJson() => {
        'upNodeId': upNodeId,
        'downNodeId': downNodeId,
        'name': name,
        'floorHeightCm': floorHeightCm,
        'flightWidthCm': flightWidthCm,
        'gapCm': gapCm,
        'leg1Heading': leg1Heading,
        'legs': legs.map((l) => l.toJson()).toList(),
      };
}

/// Indoor guidance through [building], starting on [floor], to
/// [destinationName]. [floorScaleCalibrated] false means at least one floor
/// uses the default scale, so every distance is "about". [metersPerPixel] is
/// the start floor's scale; each node's own scale is already in its
/// `xm` / `ym`. [stairs] is set only when the route goes up a staircase
/// whose shape is known; without it the key is left out of the JSON, so an
/// older Unity build reads the message as before.
class ARIndoorRouteMessage extends AROutgoingMessage {
  @override
  String get type => 'indoor_route';

  final String building;
  final int floor;
  final double metersPerPixel;
  final bool floorScaleCalibrated;

  /// The room or facility the route ends at.
  final String destinationName;

  /// Unity reports `arrived` within this many metres of the last node.
  final double arriveRadiusMeters;
  final List<ARIndoorNode> nodes;
  final ARStairs? stairs;

  const ARIndoorRouteMessage({
    required this.building,
    required this.floor,
    required this.metersPerPixel,
    required this.floorScaleCalibrated,
    required this.destinationName,
    required this.arriveRadiusMeters,
    required this.nodes,
    this.stairs,
  });

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'building': building,
        'floor': floor,
        'metersPerPixel': metersPerPixel,
        'floorScaleCalibrated': floorScaleCalibrated,
        'destinationName': destinationName,
        'arriveRadiusMeters': arriveRadiusMeters,
        'nodes': nodes.map((n) => n.toJson()).toList(),
        'stairs': ?stairs?.toJson(),
      };
}

/// Removes the route from the AR scene.
class ARClearMessage extends AROutgoingMessage {
  const ARClearMessage();
  @override
  String get type => 'clear';
  @override
  Map<String, dynamic> toJson() => {'type': type};
}

/// Asks Unity to realign the AR scene with the world.
class ARRealignMessage extends AROutgoingMessage {
  const ARRealignMessage();
  @override
  String get type => 'realign';
  @override
  Map<String, dynamic> toJson() => {'type': type};
}

/// Contract for every message received Unity → Flutter.
abstract class ARIncomingMessage {
  final String type;
  const ARIncomingMessage(this.type);
}

/// Unity has started and can take a route.
class ARReadyMessage extends ARIncomingMessage {
  const ARReadyMessage() : super('ready');
}

/// Where Unity places the user, and how far is left (metres). Any field
/// Unity leaves out or sends as something other than a number is null.
class ARStatusMessage extends ARIncomingMessage {
  final double? lat;
  final double? lng;
  final double? accuracy;
  final double? distance;

  const ARStatusMessage({this.lat, this.lng, this.accuracy, this.distance})
      : super('status');

  static double? _number(Object? v) {
    if (v is! num) return null;
    final d = v.toDouble();
    return d.isFinite ? d : null;
  }

  factory ARStatusMessage.fromJson(Map<String, dynamic> json) =>
      ARStatusMessage(
        lat: _number(json['lat']),
        lng: _number(json['lng']),
        accuracy: _number(json['accuracy']),
        distance: _number(json['distance']),
      );
}

/// Unity reports the user reached their destination.
class ARArrivedMessage extends ARIncomingMessage {
  final String? destination;

  const ARArrivedMessage({this.destination}) : super('arrived');

  factory ARArrivedMessage.fromJson(Map<String, dynamic> json) =>
      ARArrivedMessage(destination: json['destination']?.toString());
}

/// Unity read a QR code. [value] is untrusted text, e.g.
/// `UM_AR://{building}/entrance/{node}` (see `parseEntranceQr`).
class ARQRScannedMessage extends ARIncomingMessage {
  final String value;

  const ARQRScannedMessage({required this.value}) : super('qr_scanned');

  factory ARQRScannedMessage.fromJson(Map<String, dynamic> json) =>
      ARQRScannedMessage(value: json['value']?.toString() ?? '');
}

/// The user pressed Unity's Exit button (or the Back key). The native
/// bridge has already hidden Unity; it is not destroyed and keeps its route.
class ARExitMessage extends ARIncomingMessage {
  const ARExitMessage() : super('exit');
}

/// The Unity player, or the bridge to it, failed.
class ARErrorMessage extends ARIncomingMessage {
  final String message;

  const ARErrorMessage({required this.message}) : super('error');

  factory ARErrorMessage.fromJson(Map<String, dynamic> json) =>
      ARErrorMessage(message: json['message']?.toString() ?? 'Unknown error');
}

/// The typed message for an event map from the bridge, or null for an
/// unknown type. The type is under `type` (from Unity) or `event` (from the
/// bridge itself).
ARIncomingMessage? parseARIncoming(Map<String, dynamic> json) {
  switch (json['type'] ?? json['event']) {
    case 'ready':
      return const ARReadyMessage();
    case 'status':
      return ARStatusMessage.fromJson(json);
    case 'arrived':
      return ARArrivedMessage.fromJson(json);
    case 'qr_scanned':
      return ARQRScannedMessage.fromJson(json);
    case 'exit':
      return const ARExitMessage();
    case 'error':
      return ARErrorMessage.fromJson(json);
    default:
      return null;
  }
}

/// [parseARIncoming] for a raw JSON string; null when malformed.
ARIncomingMessage? parseARIncomingMessage(String raw) {
  try {
    final json = jsonDecode(raw);
    return json is Map<String, dynamic> ? parseARIncoming(json) : null;
  } catch (_) {
    return null;
  }
}
