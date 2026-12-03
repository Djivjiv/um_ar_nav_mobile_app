import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/config/app_config.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/utils/indoor_entrance.dart';
import '../../../data/repositories/repository_exception.dart';
import '../../../data/repositories/indoor_navigation_repository.dart';
import '../../../domain/services/unity_ar_route.dart';
import '../../../services/ar_permissions.dart';
import '../../../services/unity_bridge_service.dart';
import '../../bloc/navigation/outdoor_nav_cubit.dart';
import '../../bloc/search/search_cubit.dart';
import 'indoor_ar_data.dart';
import 'indoor_destination_picker.dart';
import 'test_start_node_picker.dart';
import 'unity_ar_screen.dart';

const String chooseDestinationLabel = 'Choose a room or facility';
const String changeDestinationLabel = 'Change';
const String scanEntranceQrLabel = 'Scan entrance QR';
const String chooseEntranceLabel = 'Choose my entrance';

const String indoorArNeedsRoomMessage =
    'Choose the room or facility you want to reach. Then, at its building, '
    'scan the QR code at the entrance or choose the entrance you are at.';

const String indoorArNotInBuildMessage =
    "Unity AR isn't in this build, so Indoor AR can't start.";

const String chooseEntranceTitle = 'Which entrance are you at?';

/// The AR tab: indoor AR only. GPS-based outdoor AR (the AR button on
/// outdoor routes, the camera/compass AR screen and the debug "AR test
/// route") was removed.
///
/// 1. The destination: a room or facility picked here
///    ([IndoorDestinationPicker]), else the one the Map tab's route ends at.
/// 2. The start, either way ending in the same `indoor_route` send in
///    [UnityArScreen]:
///    - "Scan entrance QR": Unity reads the code at the entrance;
///    - "Choose my entrance": a list of the building's linked entrances,
///      no QR code needed.
class ArScreen extends StatefulWidget {
  /// A building's indoor map, for the entrance list and the route;
  /// [loadIndoorBuildingData] when null.
  final IndoorLoader? loadIndoor;

  /// The destination search; the app's repositories when null.
  final SearchCubit Function(BuildContext context)? createSearch;

  /// TEMPORARY: shows "Test: start from any node" in the entrance sheet.
  final bool allowTestStartNode;

  const ArScreen({
    super.key,
    this.loadIndoor,
    this.createSearch,
    this.allowTestStartNode = kAllowTestStartNode,
  });

  @override
  State<ArScreen> createState() => _ArScreenState();
}

class _ArScreenState extends State<ArScreen> {
  /// Picked on this tab; wins over the Map tab's route.
  IndoorArTarget? _picked;
  bool _busy = false;

  IndoorLoader get _load =>
      widget.loadIndoor ?? (id) => loadIndoorBuildingData(context, id);

  /// The Map tab's route destination, when it is a room or facility.
  static IndoorArTarget? _fromRoute(NavEndpoint? to) {
    if (to == null || !hasIndoorDestination(to.placeType, to.placeId)) {
      return null;
    }
    final building = to.placeBuildingId ?? to.buildingId;
    if (building == null) return null;
    return IndoorArTarget(
      type: to.placeType!,
      id: to.placeId!,
      buildingId: building,
      name: to.label,
    );
  }

  Future<void> _pickDestination() async {
    final target = await Navigator.of(context).push<IndoorArTarget>(
      MaterialPageRoute(
        builder: (_) =>
            IndoorDestinationPicker(createSearch: widget.createSearch),
      ),
    );
    if (target != null && mounted) setState(() => _picked = target);
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(text)));
  }

  /// Unity is there and camera + location are allowed.
  Future<bool> _ready() async {
    if (!await UnityBridgeService.instance.isAvailable()) {
      _say(indoorArNotInBuildMessage);
      return false;
    }
    if (!mounted) return false;
    // Unity never opens without camera and location.
    return ensureArPermissions(context);
  }

  Future<void> _scanQr(IndoorArTarget target) async {
    if (!await _ready() || !mounted) return;
    _open(target, entranceNodeId: null);
  }

  Future<void> _chooseEntrance(IndoorArTarget target) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!await _ready() || !mounted) return;
      final IndoorBuildingData data;
      final List<BuildingEntrance> entrances;
      try {
        data = await _load(target.buildingId);
        entrances = linkedEntrances(data, target.buildingId);
      } on RepositoryException catch (e) {
        return _say(e.message);
      } catch (e) {
        debugPrint('Indoor AR entrances: $e');
        return _say(IndoorNavigationRepository.connectionErrorMessage);
      }
      if (!mounted) return;
      final allowTest = widget.allowTestStartNode;
      if (entrances.isEmpty && !allowTest) {
        return _say(noEntranceLinkedMessage);
      }
      final chosen = await showModalBottomSheet<Object>(
        context: context,
        builder: (sheet) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text(chooseEntranceTitle,
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
              for (final e in entrances)
                ListTile(
                  leading: const Icon(Icons.door_front_door_outlined),
                  title: Text(e.name),
                  onTap: () => Navigator.of(sheet).pop(e),
                ),
              // TEMPORARY developer option (kAllowTestStartNode).
              if (allowTest)
                ListTile(
                  leading: const Icon(Icons.bug_report_outlined,
                      color: Colors.deepOrange),
                  title: const Text(testStartNodeLabel,
                      style: TextStyle(color: Colors.deepOrange)),
                  onTap: () => Navigator.of(sheet).pop(_testStart),
                ),
            ],
          ),
        ),
      );
      if (chosen == null || !mounted) return;
      if (identical(chosen, _testStart)) {
        return await _pickTestStart(target, data);
      }
      _open(target,
          entranceNodeId: (chosen as BuildingEntrance).indoorNode!.id);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The sheet's result for the TEMPORARY test start tile.
  static const Object _testStart = Object();

  /// TEMPORARY: any active node on floor 1 or the destination's floor.
  Future<void> _pickTestStart(
      IndoorArTarget target, IndoorBuildingData data) async {
    final nodes = testStartNodes(
      data: data,
      buildingId: target.buildingId,
      destinationId: target.id,
      destinationType: target.type,
    );
    final nodeId = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => TestStartNodePicker(nodes: nodes)),
    );
    if (nodeId == null || !mounted) return;
    _open(target, entranceNodeId: null, testStartNodeId: nodeId);
  }

  void _open(IndoorArTarget target,
      {required String? entranceNodeId, String? testStartNodeId}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => UnityArScreen(
          buildingId: target.buildingId.toString(),
          destinationName: target.name,
          destinationType: target.type,
          destinationId: target.id,
          startEntranceNodeId: entranceNodeId,
          startTestNodeId: testStartNodeId,
          loadIndoor: widget.loadIndoor,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<OutdoorNavCubit, OutdoorNavState>(
      builder: (context, nav) {
        final target = _picked ?? _fromRoute(nav.to);
        return Scaffold(
          backgroundColor: AppColors.backgroundGray,
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 110,
                    height: 110,
                    decoration: BoxDecoration(
                      color: AppColors.primaryMaroon.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.view_in_ar,
                        size: 56, color: AppColors.primaryMaroon),
                  ),
                  const SizedBox(height: 20),
                  const Text('Indoor AR',
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: AppColors.textPrimary)),
                  const SizedBox(height: 8),
                  Text(
                    target != null
                        ? 'At the building, scan the QR code at the entrance '
                            'or choose the entrance you are at. The arrows '
                            'lead you to the room.'
                        : indoorArNeedsRoomMessage,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 14,
                        color: AppColors.textSecondary,
                        height: 1.5),
                  ),
                  const SizedBox(height: 24),
                  if (target != null)
                    _DestinationCard(
                        target: target, onChange: _pickDestination)
                  else
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: OutlinedButton.icon(
                        onPressed: _pickDestination,
                        icon: const Icon(Icons.search),
                        label: const Text(chooseDestinationLabel),
                      ),
                    ),
                  const SizedBox(height: 24),
                  _StartButton(
                    label: scanEntranceQrLabel,
                    icon: Icons.qr_code_scanner,
                    onPressed: target == null || _busy
                        ? null
                        : () => _scanQr(target),
                  ),
                  const SizedBox(height: 12),
                  _StartButton(
                    label: chooseEntranceLabel,
                    icon: Icons.door_front_door_outlined,
                    onPressed: target == null || _busy
                        ? null
                        : () => _chooseEntrance(target),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DestinationCard extends StatelessWidget {
  final IndoorArTarget target;
  final VoidCallback onChange;

  const _DestinationCard({required this.target, required this.onChange});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.accentGold),
      ),
      child: Row(
        children: [
          Icon(
              target.type == 'room'
                  ? Icons.meeting_room_outlined
                  : Icons.storefront_outlined,
              color: AppColors.accentGold,
              size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(target.name,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppColors.textPrimary)),
                if (target.buildingName != null)
                  Text(target.buildingName!,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.textSecondary)),
              ],
            ),
          ),
          TextButton(
              onPressed: onChange, child: const Text(changeDestinationLabel)),
        ],
      ),
    );
  }
}

class _StartButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  const _StartButton(
      {required this.label, required this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, color: AppColors.accentGold),
        label: Text(label,
            style: const TextStyle(
                color: AppColors.accentGold,
                fontWeight: FontWeight.bold,
                fontSize: 16)),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primaryMaroon,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }
}
