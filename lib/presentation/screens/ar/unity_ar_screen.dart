import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/config/ar_nav_config.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/utils/indoor_entrance.dart';
import '../../../data/models/floor_plan_model.dart';
import '../../../data/models/indoor_edge_model.dart';
import '../../../data/repositories/floor_plan_repository.dart';
import '../../../data/repositories/indoor_navigation_repository.dart';
import '../../../data/repositories/outdoor_ar_repository.dart';
import '../../../data/repositories/repository_exception.dart';
import '../../../domain/models/ar_messages.dart';
import '../../../domain/services/ar_network_routing.dart';
import '../../../domain/services/unity_ar_route.dart';
import '../../../services/unity_bridge_service.dart';
import '../../bloc/navigation/navigation_session_logger.dart';
import '../../bloc/navigation/outdoor_nav_cubit.dart';
import '../../widgets/arrival_feedback.dart';
import 'ar_navigation_screen.dart';

/// Shown when the outdoor route ends at a building but the destination is a
/// room or facility inside it.
const String scanEntranceQrMessage =
    "You're at the building. Scan the QR code at the entrance for indoor "
    'directions.';

/// AR navigation rendered by a native Unity player — talks to native code
/// via [UnityBridgeService] (MethodChannel + EventChannel), NOT
/// `flutter_unity_widget` (see the `unity-ar-blocked` project memory for
/// why that package doesn't build here).
///
/// The trip: the outdoor `route` (AR path network nodes) is sent when Unity
/// reports `ready`; `status` updates the distance left and ends the outdoor
/// leg within the arrival radius; scanning an entrance QR code starts the
/// `indoor_route` to the room or facility; `arrived` ends the trip.
///
/// Callers should check [UnityBridgeService.isAvailable] *before* pushing
/// this screen (see `map_screen.dart` / `ar_screen.dart`) so users go
/// straight to the working 2D/camera AR when there is no Unity player.
class UnityArScreen extends StatefulWidget {
  final List<LatLng> routePoints;
  final String buildingId;
  final String destinationName;
  final String fromName;
  final double distanceMeters;
  final LatLng? destinationLatLng;

  /// The room or facility inside the building (`'room'` / `'facility'`),
  /// for the indoor route after the entrance QR code. Null when the
  /// destination is the building itself.
  final String? destinationType;
  final String? destinationId;

  final double arriveRadiusMeters;

  /// Graph node ids of [routePoints] — handed to the camera AR fallback so
  /// it can find the destination building for the AR path network.
  final List<String> routeNodeIds;

  /// The real bridge when null.
  final UnityBridgeService? bridge;

  /// The AR path network; [OutdoorArRepository] when null.
  final Future<ArNetwork> Function()? loadArNetwork;

  /// A building's indoor map for the QR check; the floor plan, indoor and
  /// outdoor navigation repositories when null.
  final Future<IndoorBuildingData> Function(int buildingId)? loadIndoor;

  const UnityArScreen({
    super.key,
    this.bridge,
    required this.routePoints,
    required this.buildingId,
    required this.destinationName,
    this.fromName = 'Your location',
    this.distanceMeters = 0,
    this.destinationLatLng,
    this.destinationType,
    this.destinationId,
    this.arriveRadiusMeters = ArNavConfig.defaultArrivalRadiusMeters,
    this.routeNodeIds = const [],
    this.loadArNetwork,
    this.loadIndoor,
  });

  @override
  State<UnityArScreen> createState() => _UnityArScreenState();
}

class _UnityArScreenState extends State<UnityArScreen> {
  late final UnityBridgeService _bridge =
      widget.bridge ?? UnityBridgeService.instance;
  StreamSubscription<Map<String, dynamic>>? _sub;
  bool _initializing = true;
  String? _error;

  /// Where Unity says the user arrived; null until then.
  String? _arrivedAt;

  /// `navigation_sessions` logging, once Unity has really started the trip.
  /// The camera AR fallback logs its own trip. Unity reports no off-route
  /// data, so these rows stay `off_route_tracked = false`.
  NavigationSessionLogger? _analytics;

  /// The route Unity should show, (re)sent on every `ready`.
  AROutgoingMessage? _route;

  /// The outdoor leg ended at the building; waiting for the entrance QR.
  bool _atBuilding = false;

  /// Metres left, from Unity's last `status`.
  double? _remainingMeters;

  /// What the last QR code (or the outdoor arrival) led to.
  String? _notice;

  bool _qrBusy = false;

  bool get _indoor => _route is ARIndoorRouteMessage;

  bool get _goesIndoors =>
      hasIndoorDestination(widget.destinationType, widget.destinationId);

  @override
  void initState() {
    super.initState();
    _sub = _bridge.events.listen(_onUnityEvent);
    _start();
  }

  @override
  void dispose() {
    // Left without arriving → an "abandoned" end row (no-op if completed).
    _analytics?.abandon();
    _sub?.cancel();
    if (_arrivedAt == null) unawaited(_bridge.stopNavigation());
    super.dispose();
  }

  Future<void> _start() async {
    var ok = false;
    if (await _bridge.isAvailable()) {
      final route = await _outdoorRoute();
      if (!mounted) return;
      _route = route;
      ok = await _bridge.startOutdoorNavigation(route.toJson());
    }
    if (!mounted) return;
    if (ok) {
      _analytics = NavigationSessionLogger.of(
        context,
        mode: TripMode.ar,
        totalSteps: widget.routePoints.length - 1,
        fromNode: widget.routeNodeIds.firstOrNull ?? 'unknown',
        toNode:
            widget.routeNodeIds.lastOrNull ?? 'building:${widget.buildingId}',
        fromName: widget.fromName,
        toName: widget.destinationName,
        distanceMeters: widget.distanceMeters,
      )..start();
    }
    setState(() {
      _initializing = false;
      if (!ok && _error == null) {
        _error = 'Unity AR isn\'t available on this device yet.';
      }
    });
  }

  /// The AR path network route to the building (the camera AR screen's
  /// [planArRoute]), else the outdoor route's own points.
  Future<ARRouteMessage> _outdoorRoute() async {
    ArNetwork network;
    try {
      final load =
          widget.loadArNetwork ?? context.read<OutdoorArRepository>().getNetwork;
      network = await load();
    } catch (e) {
      debugPrint('🎮 [UnityAR] AR network unavailable: $e');
      network = const ArNetwork(nodes: [], edges: []);
    }
    final plan = planArRoute(
      nodes: network.nodes,
      edges: network.edges,
      fallbackRoutePoints: widget.routePoints,
      destinationBuildingId: int.tryParse(widget.buildingId),
    );
    debugPrint('🎮 [UnityAR] ${plan.description}');
    return buildOutdoorRouteMessage(
      plan: plan,
      networkNodes: network.nodes,
      routePoints: widget.routePoints,
      routeNodeIds: widget.routeNodeIds,
      destinationName: widget.destinationName,
      arriveRadiusMeters: widget.arriveRadiusMeters,
    );
  }

  void _onUnityEvent(Map<String, dynamic> event) {
    switch (parseARIncoming(event)) {
      case ARReadyMessage():
        _onReady();
      case final ARStatusMessage status:
        _onStatus(status);
      case final ARArrivedMessage arrived:
        _onArrived(arrived);
      case final ARQRScannedMessage qr:
        unawaited(_onQrScanned(qr));
      case final ARErrorMessage error:
        _onError(error);
      case _:
        debugPrint('🎮 [UnityAR] Unknown event: $event');
    }
  }

  /// Unity (re)started: give it the current route.
  void _onReady() {
    final route = _route;
    if (route == null || _arrivedAt != null) return;
    unawaited(_bridge.send(route));
  }

  void _onStatus(ARStatusMessage status) {
    final distance = status.distance;
    if (_analytics == null || _arrivedAt != null || distance == null) return;
    if (!mounted) return;
    setState(() => _remainingMeters = distance);
    // Unity's own `arrived` ends indoor routes: the outdoor radius is far
    // too wide for a room.
    if (!_indoor && distance <= widget.arriveRadiusMeters) _reachedBuilding();
  }

  /// Only a trip Unity really started can arrive, so this stays off while
  /// Unity is unavailable.
  void _onArrived(ARArrivedMessage message) {
    if (_analytics == null || _arrivedAt != null) return;
    if (!_indoor && _goesIndoors) {
      _reachedBuilding();
      return;
    }
    _finish(message.destination);
  }

  /// End of the outdoor leg: the trip ends here, unless the destination is
  /// inside the building — then the entrance QR code takes over.
  void _reachedBuilding() {
    if (!_goesIndoors) {
      _finish(null);
      return;
    }
    if (_atBuilding || !mounted) return;
    setState(() {
      _atBuilding = true;
      _notice = scanEntranceQrMessage;
    });
  }

  void _finish(String? destination) {
    final trip = _analytics;
    if (trip == null || _arrivedAt != null) return;
    trip.complete();
    unawaited(_bridge.stopNavigation());
    if (!mounted) return;
    setState(() {
      _arrivedAt = (destination == null || destination.isEmpty)
          ? widget.destinationName
          : destination;
    });
  }

  void _openSurvey() {
    final router = GoRouter.of(context);
    final tripId = _analytics?.tripId;
    Navigator.of(context).pop();
    router.push('/survey', extra: {'navigation_session_id': tripId});
  }

  void _returnToMap() {
    try {
      context.read<OutdoorNavCubit>().clearRoute();
    } catch (e) {
      debugPrint('Clear route: $e');
    }
    final router = GoRouter.of(context);
    Navigator.of(context).pop();
    router.go('/map');
  }

  /// An entrance code starts the indoor route from that entrance. The text
  /// is never trusted: the building must be the destination and the node
  /// one of its entrances in the loaded indoor map.
  Future<void> _onQrScanned(ARQRScannedMessage message) async {
    if (_analytics == null || _arrivedAt != null || _qrBusy) return;
    final qr = parseEntranceQr(message.value);
    if (qr == null) return _say(qrUnknownMessage);
    final destination = int.tryParse(widget.buildingId);
    if (destination != null && qr.buildingId != destination) {
      return _say(qrOtherBuildingMessage);
    }

    _qrBusy = true;
    try {
      final load = widget.loadIndoor ?? _loadIndoorFromRepositories;
      final data = await load(qr.buildingId);
      if (!mounted || _arrivedAt != null) return;
      final result = planEntranceIndoorRoute(
        qr: qr,
        data: data,
        destinationId: widget.destinationId,
        destinationType: widget.destinationType,
        destinationName: widget.destinationName,
      );
      final route = result.route;
      if (route == null) return _say(result.problem!);

      setState(() {
        _route = route;
        _atBuilding = true;
        _remainingMeters = null;
        _notice = 'Indoor route from ${result.entrance!.name}';
      });
      if (!await _bridge.sendIndoorRoute(route)) {
        _say('Could not send the indoor route to AR.');
      }
    } on RepositoryException catch (e) {
      _say(e.message);
    } catch (e) {
      debugPrint('🎮 [UnityAR] QR indoor route failed: $e');
      _say(IndoorNavigationRepository.connectionErrorMessage);
    } finally {
      _qrBusy = false;
    }
  }

  Future<IndoorBuildingData> _loadIndoorFromRepositories(int buildingId) async {
    final floorRepo = context.read<FloorPlanRepository>();
    final indoorRepo = context.read<IndoorNavigationRepository>();
    final nav = context.read<OutdoorNavCubit>();
    final plans = await floorRepo.getFloorsForBuilding(buildingId);
    if (!await nav.ensureGraph()) {
      throw RepositoryException(nav.state.error ??
          IndoorNavigationRepository.connectionErrorMessage);
    }
    final floors = <FloorNodes>[];
    final edges = <int, List<IndoorEdgeModel>>{};
    for (final plan in plans) {
      final id = plan.id.toString();
      floors.add((plan: plan, nodes: await indoorRepo.getNodesForFloor(id)));
      edges[plan.id] = await indoorRepo.getEdgesForFloor(id);
    }
    return IndoorBuildingData(
        floors: floors, edgesByPlanId: edges, outdoorNodes: nav.repo.nodes);
  }

  void _say(String text) {
    if (mounted) setState(() => _notice = text);
  }

  void _onError(ARErrorMessage message) {
    if (!mounted) return;
    setState(() {
      _initializing = false;
      _error = message.message;
    });
  }

  void _fallbackTo2D() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ARNavigationScreen(
          routePoints: widget.routePoints,
          fromName: widget.fromName,
          toName: widget.destinationName,
          distanceMeters: widget.distanceMeters,
          destinationLatLng: widget.destinationLatLng ??
              (widget.routePoints.isNotEmpty ? widget.routePoints.last : null),
          routeNodeIds: widget.routeNodeIds,
          destinationBuildingId: int.tryParse(widget.buildingId),
          destinationType: widget.destinationType,
          destinationId: widget.destinationId,
        ),
      ),
    );
  }

  /// The arrival flow of the camera AR screen: the SUS once per person, then
  /// the optional comment, both from [ArrivalFeedback].
  Widget _buildArrivalPanel(String destination) {
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
              24, 20, 24, MediaQuery.of(context).padding.bottom + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('🎉', style: TextStyle(fontSize: 44)),
              const SizedBox(height: 8),
              const Text('You have arrived',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primaryMaroon)),
              const SizedBox(height: 4),
              Text(destination,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              ArrivalFeedback(
                tripId: _analytics?.tripId,
                onRate: () async => _openSurvey(),
                rateButton: (onPressed) => ElevatedButton(
                  onPressed: onPressed,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 46),
                  ),
                  child: const Text('Rate your experience'),
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _returnToMap,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 44),
                ),
                child: const Text('Return to Map'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// While Unity guides: the distance left, what the last QR code did, and
  /// a realign button.
  Widget _buildGuidancePanel() {
    final remaining = _remainingMeters;
    final route = _route;
    final calibrated =
        route is! ARIndoorRouteMessage || route.floorScaleCalibrated;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.view_in_ar, color: AppColors.accentGold, size: 56),
          const SizedBox(height: 16),
          Text(
            _indoor ? 'Indoor AR guidance is on' : 'AR guidance is on',
            style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700),
          ),
          if (remaining != null) ...[
            const SizedBox(height: 8),
            Text(
              '${FloorPlanModel.distanceText(remaining, calibrated: calibrated)}'
              ' remaining',
              style: const TextStyle(color: Colors.white70),
            ),
          ],
          if (_notice != null) ...[
            const SizedBox(height: 12),
            Text(_notice!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white)),
          ],
          const SizedBox(height: 24),
          ElevatedButton.icon(
            onPressed: () => unawaited(_bridge.realign()),
            icon: const Icon(Icons.center_focus_strong,
                color: AppColors.primaryMaroon),
            label: const Text('Realign',
                style: TextStyle(color: AppColors.primaryMaroon)),
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accentGold),
          ),
        ],
      ),
    );
  }

  Widget _buildFallbackPanel() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.view_in_ar_outlined,
              color: Colors.white38, size: 56),
          const SizedBox(height: 16),
          Text(
            _error ?? 'Unity AR session ended.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 24),
          ElevatedButton.icon(
            onPressed: _fallbackTo2D,
            icon: const Icon(Icons.camera_alt, color: AppColors.primaryMaroon),
            label: const Text('Continue in Camera AR',
                style: TextStyle(color: AppColors.primaryMaroon)),
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accentGold),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Back', style: TextStyle(color: Colors.white70)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final arrivedAt = _arrivedAt;
    final Widget body;
    if (arrivedAt != null) {
      body = _buildArrivalPanel(arrivedAt);
    } else if (_initializing) {
      body = const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: AppColors.accentGold),
            SizedBox(height: 16),
            Text('Initializing AR…', style: TextStyle(color: Colors.white)),
          ],
        ),
      );
    } else if (_analytics != null && _error == null) {
      body = Center(child: _buildGuidancePanel());
    } else {
      body = Center(child: _buildFallbackPanel());
    }
    return PopScope(
      canPop: true,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: AppColors.primaryMaroon,
          foregroundColor: Colors.white,
          title: const Text('AR Navigation'),
        ),
        body: body,
      ),
    );
  }
}
