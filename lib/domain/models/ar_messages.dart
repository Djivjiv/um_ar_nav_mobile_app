import 'dart:convert';

/// Messages exchanged with the Unity AR player, as plain JSON.
///
/// Flutter → Unity: `UnityPlayer.UnitySendMessage("FlutterBridge",
/// "OnFlutterMessage", json)` (see `UnityBridge.kt`), one of `route`,
/// `indoor_route`, `clear` or `realign`.
///
/// Unity → Flutter: Unity calls the static
/// `com.example.um_ar_mobile_app.UnityBridge.onUnityMessage(json)`, one of
/// `ready`, `status`, `arrived` or `qr_scanned` (plus `error` from the
/// bridge itself).

/// Contract for every message sent Flutter → Unity.
abstract class AROutgoingMessage {
  const AROutgoingMessage();

  String get type;
  Map<String, dynamic> toJson();
  String toJsonString() => jsonEncode(toJson());
}

/// One outdoor node: an AR path network node, or a route point.
class ARRouteNode {
  final String id;
  final double lat;
  final double lng;
  final String label;

  const ARRouteNode({
    required this.id,
    required this.lat,
    required this.lng,
    this.label = '',
  });

  Map<String, dynamic> toJson() =>
      {'id': id, 'lat': lat, 'lng': lng, 'label': label};
}

/// Outdoor guidance along [nodes] to [destinationName].
class ARRouteMessage extends AROutgoingMessage {
  @override
  String get type => 'route';

  final List<ARRouteNode> nodes;
  final String destinationName;
  final double arriveRadiusMeters;

  const ARRouteMessage({
    required this.nodes,
    required this.destinationName,
    required this.arriveRadiusMeters,
  });

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'nodes': nodes.map((n) => n.toJson()).toList(),
        'destinationName': destinationName,
        'arriveRadiusMeters': arriveRadiusMeters,
      };
}

/// One indoor node, in floor-plan pixels.
class ARIndoorNode {
  final String id;
  final double x;
  final double y;
  final int floor;
  final String label;

  /// The staircase / elevator shared across floors; empty elsewhere.
  final String stairGroup;

  const ARIndoorNode({
    required this.id,
    required this.x,
    required this.y,
    required this.floor,
    this.label = '',
    this.stairGroup = '',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'x': x,
        'y': y,
        'floor': floor,
        'label': label,
        'stairGroup': stairGroup,
      };
}

/// Indoor guidance through [building], starting on [floor].
/// [floorScaleCalibrated] false means [metersPerPixel] is the default
/// stand-in and every distance is "about".
class ARIndoorRouteMessage extends AROutgoingMessage {
  @override
  String get type => 'indoor_route';

  final String building;
  final int floor;
  final double metersPerPixel;
  final bool floorScaleCalibrated;
  final List<ARIndoorNode> nodes;

  const ARIndoorRouteMessage({
    required this.building,
    required this.floor,
    required this.metersPerPixel,
    required this.floorScaleCalibrated,
    required this.nodes,
  });

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'building': building,
        'floor': floor,
        'metersPerPixel': metersPerPixel,
        'floorScaleCalibrated': floorScaleCalibrated,
        'nodes': nodes.map((n) => n.toJson()).toList(),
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
