import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/constants/app_colors.dart';
import '../../../data/repositories/building_repository.dart';
import '../../../data/repositories/facility_repository.dart';
import '../../../data/repositories/indoor_navigation_repository.dart';
import '../../../data/repositories/room_repository.dart';
import '../../bloc/search/search_cubit.dart';

/// The room or facility indoor AR leads to.
class IndoorArTarget {
  /// `'room'` or `'facility'`.
  final String type;

  /// `rooms.id` / `facilities.id`, as text.
  final String id;
  final int buildingId;
  final String name;
  final String? buildingName;

  const IndoorArTarget({
    required this.type,
    required this.id,
    required this.buildingId,
    required this.name,
    this.buildingName,
  });
}

const String indoorDestinationSearchHint = 'Search a room or facility';

/// A full-screen search for a room or facility, for indoor AR. Returns the
/// [IndoorArTarget] picked, or null. Buildings and plain indoor nodes are
/// left out: indoor AR needs a room or facility to lead to.
///
/// It runs its own [SearchCubit], so it never touches the Map tab's search.
class IndoorDestinationPicker extends StatefulWidget {
  /// The search; one over the app's repositories when null.
  final SearchCubit Function(BuildContext context)? createSearch;

  const IndoorDestinationPicker({super.key, this.createSearch});

  @override
  State<IndoorDestinationPicker> createState() =>
      _IndoorDestinationPickerState();
}

class _IndoorDestinationPickerState extends State<IndoorDestinationPicker> {
  late final SearchCubit _search = (widget.createSearch ?? _appSearch)(context);

  /// Building names by id, for the result subtitles. Best effort.
  Map<int, String> _buildingNames = const {};

  static SearchCubit _appSearch(BuildContext context) => SearchCubit(
        context.read<BuildingRepository>(),
        context.read<RoomRepository>(),
        context.read<IndoorNavigationRepository>(),
        context.read<FacilityRepository>(),
      );

  @override
  void initState() {
    super.initState();
    _loadBuildingNames();
  }

  Future<void> _loadBuildingNames() async {
    try {
      final buildings = await context.read<BuildingRepository>().getBuildings();
      if (!mounted) return;
      setState(() => _buildingNames = {
            for (final b in buildings) b.id: b.displayName ?? b.name,
          });
    } catch (e) {
      debugPrint('Indoor AR picker: building names unavailable: $e');
    }
  }

  @override
  void dispose() {
    _search.close();
    super.dispose();
  }

  void _pick(IndoorArTarget target) => Navigator.of(context).pop(target);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.primaryMaroon,
        foregroundColor: Colors.white,
        title: const Text('Indoor AR destination'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              autofocus: true,
              onChanged: _search.queryChanged,
              decoration: const InputDecoration(
                hintText: indoorDestinationSearchHint,
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(
            child: BlocBuilder<SearchCubit, SearchState>(
              bloc: _search,
              builder: (context, s) {
                switch (s.status) {
                  case SearchStatus.initial:
                    return const _Hint('Type a room name, number or '
                        'facility.');
                  case SearchStatus.loading:
                    return const Center(child: CircularProgressIndicator());
                  case SearchStatus.error:
                    return Center(
                      child: TextButton(
                        onPressed: _search.retry,
                        child: const Text(SearchCubit.failedMessage),
                      ),
                    );
                  case SearchStatus.loaded:
                    break;
                }
                final targets = [
                  for (final r in s.rooms)
                    IndoorArTarget(
                      type: 'room',
                      id: r.id.toString(),
                      buildingId: r.buildingId,
                      name: r.roomName,
                      buildingName: _buildingNames[r.buildingId],
                    ),
                  for (final f in s.facilities)
                    IndoorArTarget(
                      type: 'facility',
                      id: f.facility.id.toString(),
                      buildingId: f.facility.buildingId,
                      name: f.facility.roomName,
                      buildingName: f.buildingName ??
                          _buildingNames[f.facility.buildingId],
                    ),
                ];
                if (targets.isEmpty) {
                  return const _Hint('No rooms or facilities found.');
                }
                return ListView(
                  children: [
                    if (s.notice != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(s.notice!,
                            style: const TextStyle(
                                color: AppColors.textSecondary)),
                      ),
                    for (final t in targets)
                      ListTile(
                        leading: Icon(t.type == 'room'
                            ? Icons.meeting_room_outlined
                            : Icons.storefront_outlined),
                        title: Text(t.name),
                        subtitle: Text([
                          t.type == 'room' ? 'Room' : 'Facility',
                          ?t.buildingName,
                        ].join(' · ')),
                        onTap: () => _pick(t),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  final String text;
  const _Hint(this.text);

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textSecondary)),
        ),
      );
}
