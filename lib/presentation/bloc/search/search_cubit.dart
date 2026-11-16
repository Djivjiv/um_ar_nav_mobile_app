import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/utils/indoor_route_helpers.dart';
import '../../../data/models/building_model.dart';
import '../../../data/models/facility_model.dart';
import '../../../data/models/indoor_node_model.dart';
import '../../../data/models/room_model.dart';
import '../../../data/repositories/building_repository.dart';
import '../../../data/repositories/facility_repository.dart';
import '../../../data/repositories/indoor_navigation_repository.dart';
import '../../../data/repositories/room_repository.dart';
import '../../../domain/services/ar_info_overlay.dart' show accessRestriction;

part 'search_state.dart';

/// Unified search across buildings, rooms, facilities and indoor nodes.
class SearchCubit extends Cubit<SearchState> {
  final BuildingRepository _buildings;
  final RoomRepository _rooms;
  final IndoorNavigationRepository _indoor;

  /// Facility results, and hiding indoor nodes linked to inactive
  /// facilities.
  final FacilityRepository? _facilities;

  Timer? _debounce;

  /// Bumped by every new query / clear. A search only emits while its own
  /// number is still the latest, so a slow older query that finishes after
  /// a newer one can't overwrite the newer results.
  int _generation = 0;

  /// Debounce before a query runs.
  final Duration debounce;

  SearchCubit(this._buildings, this._rooms, this._indoor,
      [this._facilities, this.debounce = const Duration(milliseconds: 300)])
      : super(const SearchState.initial());

  /// Shown above the results when closed rooms / facilities could not be
  /// checked, so some listed indoor places may be closed.
  static const String closedCheckNotice =
      'Could not check which rooms and facilities are closed — some '
      'indoor places listed may be unavailable.';

  /// Shown when the search failed, so it can't be read as "nothing found".
  static const String failedMessage =
      'Could not search. Check your connection.';

  /// Runs the failed search again.
  void retry() => queryChanged(state.query);

  void queryChanged(String raw) {
    final query = raw.trim();
    _debounce?.cancel();
    final generation = ++_generation;
    if (query.isEmpty) {
      emit(const SearchState.initial());
      return;
    }
    emit(state.copyWith(status: SearchStatus.loading, query: query));
    _debounce = Timer(debounce, () => _run(query, generation));
  }

  bool _stale(int generation) => isClosed || generation != _generation;

  Future<void> _run(String query, int generation) async {
    try {
      final allBuildings = await _buildings.getBuildings();
      final lower = query.toLowerCase();
      final buildingHits = allBuildings
          .where((b) =>
              b.name.toLowerCase().contains(lower) ||
              (b.shortName ?? '').toLowerCase().contains(lower) ||
              (b.displayName ?? '').toLowerCase().contains(lower))
          .take(8)
          .toList();

      final roomHits = await _rooms.searchRooms(query);
      if (_stale(generation)) return;

      // Active rows only; offline, the saved copy. Throws (→ Retry) when
      // neither is available, like the room search.
      final facilityRows =
          await _facilities?.getAllFacilityRows() ?? const [];
      final facilityHits = matchFacilities(facilityRows, query);
      if (_stale(generation)) return;

      // Hide nodes linked to inactive rooms / facilities. If either list
      // can't be loaded the results still show, with a visible notice.
      String? notice;
      var inactiveRooms = const <int>{};
      var inactiveFacilities = const <int>{};
      try {
        inactiveRooms = await _rooms.inactiveRoomIds();
        inactiveFacilities =
            await _facilities?.inactiveFacilityIds() ?? const <int>{};
      } catch (e) {
        debugPrint('🔎 Search: $e');
        notice = closedCheckNotice;
      }
      final nodeHits = (await _indoor.searchNodes(query))
          .where((n) => isLinkedPlaceActive(n,
              inactiveRoomIds: inactiveRooms,
              inactiveFacilityIds: inactiveFacilities))
          .toList();
      if (_stale(generation)) return;

      emit(SearchState(
        status: SearchStatus.loaded,
        query: query,
        buildings: buildingHits,
        rooms: roomHits.take(10).toList(),
        facilities: facilityHits.take(10).toList(),
        indoorNodes: nodeHits.take(10).toList(),
        notice: notice,
      ));
    } catch (_) {
      if (_stale(generation)) return;
      emit(state.copyWith(status: SearchStatus.error));
    }
  }

  /// Facility rows (from [FacilityRepository.getAllFacilityRows]: active
  /// only, with `buildings(id, name)`) that match [query], best first:
  /// name or room number, then description, then the building's name.
  /// Within each group, sorted by building, then facility name.
  ///
  /// Restricted places are kept, labelled with [accessRestriction] — the
  /// same wording as the AR card — so nobody is sent there unaware.
  static List<FacilityHit> matchFacilities(
      List<Map<String, dynamic>> rows, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    bool has(Object? v) => (v ?? '').toString().toLowerCase().contains(q);

    final ranked = <(int, FacilityHit)>[];
    for (final row in rows) {
      final f = FacilityModel.fromMap(row);
      final buildingName = (row['buildings'] as Map?)?['name']?.toString();
      final int rank;
      if (has(f.roomName) || has(f.roomNumber)) {
        rank = 0;
      } else if (f.description.any(has)) {
        rank = 1;
      } else if (has(buildingName)) {
        rank = 2;
      } else {
        continue;
      }
      ranked.add((
        rank,
        FacilityHit(f,
            buildingName: buildingName,
            access: accessRestriction(f.accessLevel)),
      ));
    }
    String key(String? s) => (s ?? '').toLowerCase();
    ranked.sort((a, b) {
      if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
      final byBuilding =
          key(a.$2.buildingName).compareTo(key(b.$2.buildingName));
      if (byBuilding != 0) return byBuilding;
      return key(a.$2.facility.roomName).compareTo(key(b.$2.facility.roomName));
    });
    return [for (final r in ranked) r.$2];
  }

  void clear() {
    _debounce?.cancel();
    _generation++;
    emit(const SearchState.initial());
  }

  /// A result was tapped in the search overlay — hand it to the map to pin.
  void pickPlace(Map<String, dynamic> place) =>
      emit(state.copyWith(pickedPlace: place));

  /// The map has handled the picked place.
  void consumePickedPlace() =>
      emit(state.copyWith(clearPickedPlace: true));

  @override
  Future<void> close() {
    _debounce?.cancel();
    return super.close();
  }
}
