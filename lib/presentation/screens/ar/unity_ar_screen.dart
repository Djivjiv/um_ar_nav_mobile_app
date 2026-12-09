import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/ar_nav_config.dart';
import '../../../core/constants/app_colors.dart';
import '../../../data/models/floor_plan_model.dart';
import '../../../data/repositories/indoor_navigation_repository.dart';
import '../../../data/repositories/repository_exception.dart';
import '../../../domain/models/ar_messages.dart';
import '../../../domain/services/indoor_steps.dart';
import '../../../domain/services/off_route_tracker.dart';
import '../../../domain/services/unity_ar_route.dart';
import '../../../services/unity_bridge_service.dart';
import '../../bloc/navigation/navigation_session_logger.dart';
import '../../bloc/navigation/outdoor_nav_cubit.dart';
import '../../widgets/arrival_feedback.dart';
import 'indoor_ar_data.dart';

/// Shown until an entrance QR code is scanned.
const String scanEntranceQrMessage =
    'Scan the QR code at the building entrance for indoor directions.';

/// Shown while the route from a chosen entrance is being planned.
const String planningFromEntranceMessage =
    'Planning the route from your entrance…';

/// TEMPORARY: on arrival after a test start (no trip row, no survey).
const String testTripNotLoggedMessage = 'Test trip: not logged.';

/// Shown when the Unity AR player is not in this build or did not start.
const String unityUnavailableMessage =
    "Unity AR isn't available on this device yet.";

/// Shown after Unity's Exit button (or Back key) hid the AR view.
const String arClosedMessage = 'AR closed';

/// Indoor AR rendered by a native Unity player. It talks to native code
/// through [UnityBridgeService] (MethodChannel + EventChannel), not
/// `flutter_unity_widget`.
///
/// Indoor only; GPS-based outdoor AR was removed. The trip:
/// 1. Unity opens with no route (`startIndoorNavigation`).
/// 2. The start entrance comes from one of two places, and both end in the
///    same `indoor_route` send ([_acceptRoute]):
///    - [startEntranceNodeId] ("Choose my entrance"): planned right away and
///      sent once Unity reports `ready`;
///    - otherwise Unity reads the entrance QR code (`qr_scanned`), which is
///      checked against the destination building's indoor map and sent at
///      once.
/// 3. Every later `ready` (a restarted player) gets the route again.
/// 4. Unity's `arrived` ends the trip.
///
/// Unity is never closed, only hidden behind the app: its Exit button sends
/// `exit` (the native side brings the app to the front), and this screen
/// stays open showing "AR closed" with the route, destination and trip kept.
/// "Reopen AR" shows Unity again and resends `clear` + `indoor_route` at
/// once, since a reopened player sends no new `ready`. Arrival and leaving
/// this screen also just hide Unity. A Unity player still alive from an
/// earlier visit is reused the same way (its old route is cleared first).
///
/// Trip logging (`navigation_sessions`, mode `ar`) starts with the first
/// accepted route: `from_node` is the start entrance's indoor node,
/// `to_node` the room / facility id, with the route's metres and
/// turn-by-turn steps. Errors are counted like 2D trips: an off-route event
/// when Unity's remaining distance grows [ArNavConfig.indoorOffRouteMeters]
/// above the closest the user has been, and a reroute when a new entrance
/// replaces the route mid-trip.
class UnityArScreen extends StatefulWidget {
  /// The destination building (`buildings.id`), as text.
  final String buildingId;
  final String destinationName;

  /// The room or facility inside the building (`'room'` / `'facility'`).
  /// Without one the QR code only tells the user which entrance they're at.
  final String? destinationType;
  final String? destinationId;

  /// "Choose my entrance": the entrance's indoor node id. Null = scan the
  /// entrance QR code.
  final String? startEntranceNodeId;

  /// TEMPORARY developer option (`kAllowTestStartNode`): start from this
  /// indoor node instead of an entrance. Wins over [startEntranceNodeId].
  final String? startTestNodeId;

  /// The real bridge when null.
  final UnityBridgeService? bridge;

  /// A building's indoor map; [loadIndoorBuildingData] when null.
  final IndoorLoader? loadIndoor;

  const UnityArScreen({
    super.key,
    this.bridge,
    required this.buildingId,
    required this.destinationName,
    this.destinationType,
    this.destinationId,
    this.startEntranceNodeId,
    this.startTestNodeId,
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

  /// Unity opened (`startIndoorNavigation` succeeded).
  bool _unityStarted = false;

  /// Unity has reported `ready` at least once.
  bool _unityReady = false;

  /// Where Unity says the user arrived; null until then.
  String? _arrivedAt;

  /// Unity's Exit hid the AR view; "Reopen AR" shows it again.
  bool _exited = false;

  /// `navigation_sessions` logging; starts with the first accepted route.
  NavigationSessionLogger? _analytics;

  /// The indoor route Unity should show, (re)sent on every `ready`. Null
  /// until an entrance is accepted.
  ARIndoorRouteMessage? _route;

  /// Metres left, from Unity's last `status`.
  double? _remainingMeters;

  /// The least remaining distance Unity has reported on this route.
  double? _closestMeters;

  final OffRouteTracker _offRoute = OffRouteTracker(
    enterMeters: ArNavConfig.indoorOffRouteMeters,
    exitMeters: ArNavConfig.indoorOffRouteMeters -
        ArNavConfig.indoorOffRouteHysteresisMeters,
    // Unity's `accuracy` is a GPS figure, meaningless indoors.
    maxAccuracyMeters: double.infinity,
  );

  /// What the last entrance (QR or chosen) led to.
  late String? _notice =
      widget.startEntranceNodeId == null && widget.startTestNodeId == null
      ? scanEntranceQrMessage
      : planningFromEntranceMessage;

  bool _busy = false;

  IndoorLoader get _load =>
      widget.loadIndoor ?? (id) => loadIndoorBuildingData(context, id);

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
    // Hidden, never destroyed (arrival already hid it).
    if (_arrivedAt == null) unawaited(_bridge.hide());
    super.dispose();
  }

  Future<void> _start() async {
    var ok = false;
    var warm = false;
    if (await _bridge.isAvailable()) {
      // A player hidden by an earlier visit comes back with no new `ready`.
      warm = await _bridge.isRunning();
      // No route yet: it comes from the entrance.
      ok = await _bridge.startIndoorNavigation(const <String, dynamic>{});
    }
    if (!mounted) return;
    if (ok && warm) {
      _unityReady = true;
      // The earlier visit's route is still in the scene.
      await _bridge.clear();
      if (!mounted) return;
    }
    setState(() {
      _initializing = false;
      _unityStarted = ok;
      if (!ok && _error == null) _error = unityUnavailableMessage;
    });
    final testNode = widget.startTestNodeId;
    final entrance = widget.startEntranceNodeId;
    if (ok && testNode != null) {
      await _planFromTestNode(testNode);
    } else if (ok && entrance != null) {
      await _planFromChosenEntrance(entrance);
    }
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
      case ARExitMessage():
        _onExit();
      case final ARErrorMessage error:
        _onError(error);
      case _:
        debugPrint('🎮 [UnityAR] Unknown event: $event');
    }
  }

  /// Unity (re)started: give it the indoor route, if there is one yet.
  void _onReady() {
    _unityReady = true;
    final route = _route;
    if (route == null || _arrivedAt != null) return;
    unawaited(_bridge.sendIndoorRoute(route));
  }

  /// Unity's Exit: the native side already brought the app to the front
  /// (hiding again here is a harmless backup). The screen stays open: route,
  /// destination and trip are kept for "Reopen AR".
  void _onExit() {
    debugPrint('🎮 [UnityAR] AR exit received');
    unawaited(_bridge.hide());
    if (!mounted || !_unityStarted) return;
    setState(() => _exited = true);
  }

  /// "Reopen AR": shows the hidden player again. It returns through
  /// onNewIntent with no new `ready`, so the route goes now: `clear`, then
  /// `indoor_route`. (If Android had closed it, its `ready` resends anyway.)
  Future<void> _reopen() async {
    debugPrint('🎮 [UnityAR] AR reopen');
    final ok = await _bridge.startIndoorNavigation(const <String, dynamic>{});
    if (!mounted) return;
    if (!ok) {
      setState(() => _error = unityUnavailableMessage);
      return;
    }
    setState(() => _exited = false);
    final route = _route;
    if (route == null || _arrivedAt != null) return;
    await _bridge.clear();
    if (!await _bridge.sendIndoorRoute(route)) {
      debugPrint('🎮 [UnityAR] reopen: indoor_route not delivered yet');
    }
  }

  /// "Back to route": leaves AR for the screen it was opened from, where the
  /// destination is still chosen.
  void _backToRoute() => Navigator.of(context).pop();

  /// The distance left, and off-route events: the remaining distance
  /// growing well above the closest the user has been.
  void _onStatus(ARStatusMessage status) {
    final distance = status.distance;
    final trip = _analytics;
    if (!_hasTrip || _arrivedAt != null || _route == null) return;
    if (distance == null || !mounted) return;
    if (trip != null) {
      final closest = _closestMeters == null || distance < _closestMeters!
          ? distance
          : _closestMeters!;
      _closestMeters = closest;
      if (_offRoute.update(distance - closest)) {
        trip.recordOffRoute();
      } else if (_offRoute.tracked) {
        trip.markOffRouteTracked();
      }
    }
    setState(() => _remainingMeters = distance);
  }

  /// TEMPORARY test start: the trip is never logged to
  /// `navigation_sessions` (no row, no survey or comment on arrival).
  bool get _isTestStart => widget.startTestNodeId != null;

  /// A trip is under way: logged, or an unlogged test start.
  bool get _hasTrip => _analytics != null || _isTestStart;

  /// Only a trip with an accepted route can arrive.
  void _onArrived(ARArrivedMessage message) {
    if (!_hasTrip || _arrivedAt != null || _route == null) return;
    _finish(message.destination);
  }

  void _finish(String? destination) {
    if (!_hasTrip || _arrivedAt != null) return;
    _analytics?.complete();
    // Hidden, not stopped: Unity keeps its state.
    unawaited(_bridge.hide());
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

  /// "Choose my entrance": plan now, send on `ready`.
  Future<void> _planFromChosenEntrance(String entranceNodeId) async {
    final building = int.tryParse(widget.buildingId);
    if (building == null) return _say(qrUnknownMessage);
    await _withIndoorData(building, (data) {
      final result = planChosenEntranceIndoorRoute(
        buildingId: building,
        entranceNodeId: entranceNodeId,
        data: data,
        destinationId: widget.destinationId,
        destinationType: widget.destinationType,
        destinationName: widget.destinationName,
      );
      return _acceptRoute(result, sendNow: _unityReady);
    });
  }

  /// TEMPORARY test start: plan from any node now, send on `ready`.
  Future<void> _planFromTestNode(String nodeId) async {
    final building = int.tryParse(widget.buildingId);
    if (building == null) return _say(qrUnknownMessage);
    await _withIndoorData(building, (data) {
      final result = planTestStartIndoorRoute(
        buildingId: building,
        startNodeId: nodeId,
        data: data,
        destinationId: widget.destinationId,
        destinationType: widget.destinationType,
        destinationName: widget.destinationName,
      );
      return _acceptRoute(result, sendNow: _unityReady);
    });
  }

  /// An entrance code starts the indoor route from that entrance. The text
  /// is never trusted: the building must be the destination and the node
  /// one of its entrances in the loaded indoor map.
  Future<void> _onQrScanned(ARQRScannedMessage message) async {
    if (!_unityStarted || _arrivedAt != null || _busy) return;
    final qr = parseEntranceQr(message.value);
    if (qr == null) return _say(qrUnknownMessage);
    final destination = int.tryParse(widget.buildingId);
    if (destination != null && qr.buildingId != destination) {
      return _say(qrOtherBuildingMessage);
    }
    await _withIndoorData(qr.buildingId, (data) {
      final result = planEntranceIndoorRoute(
        qr: qr,
        data: data,
        destinationId: widget.destinationId,
        destinationType: widget.destinationType,
        destinationName: widget.destinationName,
      );
      // Unity just read the code, so it is running: send now.
      return _acceptRoute(result, sendNow: true);
    });
  }

  /// Loads [buildingId]'s indoor map and runs [then] with it; a failure is
  /// shown to the user.
  Future<void> _withIndoorData(int buildingId,
      Future<void> Function(IndoorBuildingData data) then) async {
    if (_busy) return;
    _busy = true;
    try {
      final data = await _load(buildingId);
      if (!mounted || _arrivedAt != null) return;
      await then(data);
    } on RepositoryException catch (e) {
      _say(e.message);
    } catch (e) {
      debugPrint('🎮 [UnityAR] indoor route failed: $e');
      _say(IndoorNavigationRepository.connectionErrorMessage);
    } finally {
      _busy = false;
    }
  }

  /// The one place a planned route (QR or chosen entrance) becomes the
  /// trip's route and is sent to Unity as `indoor_route`.
  Future<void> _acceptRoute(QrIndoorRoute result,
      {required bool sendNow}) async {
    final route = result.route;
    if (route == null) return _say(result.problem!);
    final entranceName =
        result.entrance?.name ?? result.startName ?? 'the entrance';

    final trip = _analytics;
    if (_isTestStart) {
      // TEMPORARY test start: not logged.
      _offRoute.reset();
    } else if (trip == null) {
      final stats = indoorRouteStats(route);
      _analytics = NavigationSessionLogger.of(
        context,
        mode: TripMode.ar,
        fromNode: route.nodes.first.id,
        toNode: widget.destinationId ?? 'building:${widget.buildingId}',
        fromName: entranceName,
        toName: widget.destinationName,
        distanceMeters: stats.meters,
        totalSteps: stats.steps,
      )..start();
    } else {
      // A new entrance mid-trip: the route was recalculated.
      trip.recordReroute();
      _offRoute.reset();
    }

    setState(() {
      _route = route;
      _remainingMeters = null;
      _closestMeters = null;
      _notice = 'Indoor route from $entranceName';
    });
    if (sendNow && !await _bridge.sendIndoorRoute(route)) {
      _say('Could not send the indoor route to AR.');
    }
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

  /// The arrival flow: the SUS once per person, then the optional comment,
  /// both from [ArrivalFeedback].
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
              if (_isTestStart)
                const Text(testTripNotLoggedMessage,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary))
              else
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

  /// While Unity guides: the distance left, what the last entrance led to,
  /// and a realign button.
  Widget _buildGuidancePanel() {
    final remaining = _remainingMeters;
    final route = _route;
    final calibrated = route == null || route.floorScaleCalibrated;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.view_in_ar, color: AppColors.accentGold, size: 56),
          const SizedBox(height: 16),
          Text(
            route != null
                ? 'Indoor AR guidance is on'
                : 'Indoor AR is waiting for your entrance',
            textAlign: TextAlign.center,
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

  /// After Unity's Exit: the trip is kept; reopen AR or go back.
  Widget _buildClosedPanel() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.view_in_ar_outlined,
              color: AppColors.accentGold, size: 56),
          const SizedBox(height: 16),
          const Text(arClosedMessage,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text('Route to ${widget.destinationName}',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70)),
          const SizedBox(height: 24),
          ElevatedButton.icon(
            onPressed: () => unawaited(_reopen()),
            icon: const Icon(Icons.view_in_ar, color: AppColors.primaryMaroon),
            label: const Text('Reopen AR',
                style: TextStyle(color: AppColors.primaryMaroon)),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.accentGold,
              minimumSize: const Size(220, 48),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _backToRoute,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Colors.white54),
              minimumSize: const Size(220, 48),
            ),
            child: const Text('Back to route'),
          ),
        ],
      ),
    );
  }

  /// Unity is missing or failed; the user goes back.
  Widget _buildUnavailablePanel() {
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
    } else if (_unityStarted && _error == null && _exited) {
      body = Center(child: _buildClosedPanel());
    } else if (_unityStarted && _error == null) {
      body = Center(child: _buildGuidancePanel());
    } else {
      body = Center(child: _buildUnavailablePanel());
    }
    return PopScope(
      canPop: true,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: AppColors.primaryMaroon,
          foregroundColor: Colors.white,
          title: const Text('Indoor AR'),
        ),
        body: body,
      ),
    );
  }
}
