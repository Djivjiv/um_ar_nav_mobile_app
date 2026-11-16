import 'package:collection/collection.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/utils/json_utils.dart';
import '../local/offline_cache.dart';
import '../models/building_model.dart';
import 'repository_exception.dart';

class BuildingRepository {
  final SupabaseClient _client;
  final OfflineCache _offline;
  BuildingRepository([SupabaseClient? client, OfflineCache? offline])
      : _client = client ?? Supabase.instance.client,
        _offline = offline ?? OfflineCache.instance;

  static const String cacheKey = 'buildings';

  List<BuildingModel>? _cache;

  /// Active buildings ([J.activeRows]: missing / null `is_active` counts as
  /// active). Network first; offline, the last saved copy. Buildings without
  /// a position are kept, with [BuildingModel.hasLocation] false.
  Future<List<BuildingModel>> getBuildings({bool forceRefresh = false}) async {
    if (_cache != null && !forceRefresh) return _cache!;
    try {
      final rows = await _offline.fetch<List<dynamic>>(
        cacheKey,
        () async => await _client.from('buildings').select().order('name'),
      );
      _cache = J.activeRows(rows).map(BuildingModel.fromMap).toList();
      return _cache!;
    } catch (e) {
      throw RepositoryException.logged('Could not load buildings.', e);
    }
  }

  /// One building, with or without a position (as in [getBuildings]).
  Future<BuildingModel?> getBuildingById(int id) async {
    final cached = _cache?.firstWhereOrNull((b) => b.id == id);
    if (cached != null) return cached;
    try {
      final row =
          await _client.from('buildings').select().eq('id', id).maybeSingle();
      return row == null ? null : BuildingModel.fromMap(row);
    } catch (_) {
      // Offline: look in the saved building list.
      try {
        final all = await getBuildings();
        final hit = all.firstWhereOrNull((b) => b.id == id);
        if (hit != null) return hit;
      } catch (_) {}
      throw RepositoryException('Could not load that building.');
    }
  }
}
