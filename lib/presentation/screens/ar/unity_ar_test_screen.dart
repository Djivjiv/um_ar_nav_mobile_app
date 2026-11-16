import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../domain/models/ar_messages.dart';
import '../../../domain/services/ar_test_route.dart';
import '../../../services/unity_bridge_service.dart';
import '../../widgets/route_start_picker.dart';

/// Debug builds only (the AR tab's "AR test route" button): opens the Unity
/// player with [buildArTestRoute] from the phone's GPS fix and lists what
/// Unity sends back. It uses the same bridge calls as a real trip
/// ([UnityBridgeService.startOutdoorNavigation], then
/// [UnityBridgeService.sendRoute] on `ready`), but reads and writes no
/// database rows and logs no trip.
class UnityArTestScreen extends StatefulWidget {
  /// The real bridge when null.
  final UnityBridgeService? bridge;

  /// The phone's position; [currentUserLocation] when null.
  final LocateUser? locate;

  const UnityArTestScreen({super.key, this.bridge, this.locate});

  @override
  State<UnityArTestScreen> createState() => _UnityArTestScreenState();
}

class _UnityArTestScreenState extends State<UnityArTestScreen> {
  late final UnityBridgeService _bridge =
      widget.bridge ?? UnityBridgeService.instance;
  StreamSubscription<Map<String, dynamic>>? _sub;

  ARRouteMessage? _route;
  String? _problem;
  bool _started = false;

  /// What Unity sent back (and what was sent to it), oldest first.
  final List<String> _log = [];

  @override
  void initState() {
    super.initState();
    _sub = _bridge.events.listen(
      _onUnityEvent,
      onError: (Object e) => _add('bridge error: $e'),
    );
    _start();
  }

  @override
  void dispose() {
    _sub?.cancel();
    if (_started) unawaited(_bridge.stopNavigation());
    super.dispose();
  }

  Future<void> _start() async {
    final here = await (widget.locate ?? currentUserLocation)();
    if (!mounted) return;
    if (here == null) {
      return setState(() => _problem = noLocationReason);
    }
    final route = buildArTestRoute(here);
    setState(() => _route = route);

    if (!await _bridge.isAvailable()) {
      if (mounted) {
        setState(() => _problem = "Unity AR isn't in this build, so the "
            'route was not sent.');
      }
      return;
    }
    final ok = await _bridge.startOutdoorNavigation(route.toJson());
    if (!mounted) return;
    setState(() {
      _started = ok;
      if (!ok) _problem = 'Unity did not start.';
    });
    if (ok) _add('started Unity; the route is sent on ready');
  }

  void _onUnityEvent(Map<String, dynamic> event) {
    switch (parseARIncoming(event)) {
      case ARReadyMessage():
        _add('ready');
        // Not after a failed start (no Unity, no GPS fix).
        final route = _route;
        if (route != null && _problem == null) unawaited(_sendRoute(route));
      case final ARStatusMessage s:
        _add('status: ${_meters(s.distance)} left · accuracy '
            '${_meters(s.accuracy)} · ${_coord(s.lat)}, ${_coord(s.lng)}');
      case final ARArrivedMessage a:
        _add('arrived: ${a.destination ?? '(no name)'}');
      case final ARQRScannedMessage qr:
        _add('qr_scanned: ${qr.value}');
      case final ARErrorMessage e:
        _add('error: ${e.message}');
      case _:
        _add('unknown: $event');
    }
  }

  Future<void> _sendRoute(ARRouteMessage route) async {
    final sent = await _bridge.sendRoute(route);
    _add(sent ? 'sent route (${route.nodes.length} points)' : 'route NOT sent');
  }

  void _add(String line) {
    if (mounted) setState(() => _log.add(line));
  }

  static String _meters(double? v) =>
      v == null ? '—' : '${v.toStringAsFixed(1)} m';

  static String _coord(double? v) => v == null ? '—' : v.toStringAsFixed(6);

  @override
  Widget build(BuildContext context) {
    final route = _route;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.primaryMaroon,
        foregroundColor: Colors.white,
        title: const Text('AR test route (debug)'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (route == null && _problem == null)
            const Text('Getting your location…'),
          if (route != null) ...[
            const Text('Route sent to Unity',
                style: TextStyle(fontWeight: FontWeight.bold)),
            for (final (i, n) in route.nodes.indexed)
              Text('${n.label}: ${arTestRouteMeters[i].toStringAsFixed(0)} m '
                  'north · ${_coord(n.lat)}, ${_coord(n.lng)}'),
          ],
          if (_problem != null) ...[
            const SizedBox(height: 12),
            Text(_problem!, style: const TextStyle(color: Colors.red)),
          ],
          const SizedBox(height: 16),
          const Text('From Unity',
              style: TextStyle(fontWeight: FontWeight.bold)),
          if (_log.isEmpty) const Text('Nothing yet.'),
          for (final line in _log)
            Text(line, style: const TextStyle(fontFamily: 'monospace')),
        ],
      ),
    );
  }
}
