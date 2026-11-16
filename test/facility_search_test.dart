import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:um_ar_mobile_app/core/network/connectivity_service.dart';
import 'package:um_ar_mobile_app/data/local/offline_cache.dart';
import 'package:um_ar_mobile_app/data/models/building_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/data/models/room_model.dart';
import 'package:um_ar_mobile_app/data/repositories/building_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/facility_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/indoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/repository_exception.dart';
import 'package:um_ar_mobile_app/data/repositories/room_repository.dart';
import 'package:um_ar_mobile_app/presentation/bloc/search/search_cubit.dart';

/// Facility rows as `getAllFacilityRows` returns them (with `buildings`).
final _rows = <Map<String, dynamic>>[
  {
    'id': 1,
    'roomname': 'Registrar',
    'room_number': 'R-101',
    'building_id': 5,
    'buildings': {'id': 5, 'name': 'Admin Building'},
    'description': ['Enrollment and transcripts'],
    'access_level': 'public',
  },
  {
    'id': 2,
    'roomname': 'Cashier',
    'building_id': 6,
    'buildings': {'id': 6, 'name': 'Library'},
    'description': ['Tuition payments, enrollment fees'],
    'access_level': 'staff_only',
  },
  {
    'id': 3,
    'roomname': 'Clinic',
    'building_id': 6,
    'buildings': {'id': 6, 'name': 'Library'},
    'description': const [],
    'access_level': 'students_and_faculty',
  },
  {
    'id': 4,
    'roomname': 'Guidance Office',
    'building_id': 5,
    'buildings': {'id': 5, 'name': 'Admin Building'},
    'access_level': 'Faculty only (old free text)',
  },
];

List<int> ids(Iterable<FacilityHit> hits) =>
    [for (final h in hits) h.facility.id];

class FakeBuildings implements BuildingRepository {
  @override
  Future<List<BuildingModel>> getBuildings({bool forceRefresh = false}) async =>
      const [];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeRooms implements RoomRepository {
  @override
  Future<List<RoomModel>> searchRooms(String query) async => const [];
  @override
  Future<Set<int>> inactiveRoomIds() async => const {};
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeIndoor implements IndoorNavigationRepository {
  @override
  Future<List<IndoorNodeModel>> searchNodes(String query) async => const [];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeFacilities implements FacilityRepository {
  List<Map<String, dynamic>> rows = _rows;
  Object? error;
  int calls = 0;

  @override
  Future<List<Map<String, dynamic>>> getAllFacilityRows() async {
    calls++;
    if (error != null) throw error!;
    return rows;
  }

  @override
  Future<Set<int>> inactiveFacilityIds() async => const {};
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  group('matchFacilities', () {
    test('finds by name and by room number, in any case', () {
      expect(ids(SearchCubit.matchFacilities(_rows, 'rEgIs')), [1]);
      expect(ids(SearchCubit.matchFacilities(_rows, 'r-101')), [1]);
    });

    test('finds by description', () {
      expect(ids(SearchCubit.matchFacilities(_rows, 'tuition')), [2]);
    });

    test('finds by building name, with the building on each hit', () {
      final hits = SearchCubit.matchFacilities(_rows, 'library');
      expect(ids(hits), [2, 3]); // Cashier, Clinic — by name
      expect(hits.map((h) => h.buildingName).toSet(), {'Library'});
    });

    test('name matches come before description, then building matches', () {
      // "enrollment" is in two descriptions; "Admin" only a building.
      expect(ids(SearchCubit.matchFacilities(_rows, 'enrollment')), [1, 2]);
      final rows = [
        ..._rows,
        {
          'id': 9,
          'roomname': 'Admin Records',
          'building_id': 6,
          'buildings': {'id': 6, 'name': 'Library'},
        },
      ];
      // Admin Records (name) first, then the Admin Building's two (building),
      // sorted by facility name.
      expect(ids(SearchCubit.matchFacilities(rows, 'admin')), [9, 4, 1]);
    });

    test('same rank: sorted by building, then facility name', () {
      final rows = [
        {'id': 1, 'roomname': 'Office B', 'buildings': {'name': 'Zeta'}},
        {'id': 2, 'roomname': 'Office C', 'buildings': {'name': 'Alpha'}},
        {'id': 3, 'roomname': 'Office A', 'buildings': {'name': 'Alpha'}},
      ];
      expect(ids(SearchCubit.matchFacilities(rows, 'office')), [3, 2, 1]);
    });

    test('access_level becomes the AR card wording; public shows nothing', () {
      String? access(int id) => SearchCubit.matchFacilities(_rows, 'a')
          .followedBy(SearchCubit.matchFacilities(_rows, 'r'))
          .firstWhere((h) => h.facility.id == id)
          .access;
      expect(access(1), isNull);
      expect(access(2), 'Staff only');
      expect(access(3), 'Students and faculty only');
      // Old free text never reaches the screen raw.
      expect(access(4), 'Restricted access');
    });

    test('a blank query or no hit finds nothing', () {
      expect(SearchCubit.matchFacilities(_rows, '  '), isEmpty);
      expect(SearchCubit.matchFacilities(_rows, 'zzz'), isEmpty);
    });
  });

  group('SearchCubit facilities', () {
    late FakeFacilities facilities;
    late SearchCubit cubit;

    setUp(() {
      facilities = FakeFacilities();
      cubit = SearchCubit(FakeBuildings(), FakeRooms(), FakeIndoor(),
          facilities, Duration.zero);
    });
    tearDown(() => cubit.close());

    test('facility hits are part of the results', () async {
      cubit.queryChanged('clinic');
      await settle();
      expect(cubit.state.status, SearchStatus.loaded);
      expect(ids(cubit.state.facilities), [3]);
      expect(cubit.state.isEmpty, isFalse);
    });

    test('long lists are cut to 10 facilities', () async {
      facilities.rows = [
        for (var i = 0; i < 12; i++) {'id': i, 'roomname': 'Office $i'},
      ];
      cubit.queryChanged('office');
      await settle();
      expect(cubit.state.facilities, hasLength(10));
    });

    test('a failed facility load is an error with Retry, like rooms',
        () async {
      facilities.error = RepositoryException('no connection');
      cubit.queryChanged('clinic');
      await settle();
      expect(cubit.state.status, SearchStatus.error);
      expect(cubit.state.query, 'clinic');

      facilities.error = null;
      cubit.retry();
      expect(cubit.state.status, SearchStatus.loading);
      await settle();
      expect(cubit.state.status, SearchStatus.loaded);
      expect(ids(cubit.state.facilities), [3]);
    });
  });

  group('is_active, through the real repository (offline copy)', () {
    late OfflineCache cache;
    final unreachable = SupabaseClient('http://127.0.0.1:9', 'test-key');

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      cache = OfflineCache(
        connectivity: ConnectivityService(probe: () async => false),
        networkTimeout: const Duration(seconds: 3),
      );
      await cache.save(FacilityRepository.allCacheKey, [
        {'id': 1, 'roomname': 'Open Lab', 'is_active': true},
        {'id': 2, 'roomname': 'Closed Lab', 'is_active': false},
        {'id': 3, 'roomname': 'Null Lab', 'is_active': null},
        {'id': 4, 'roomname': 'Old Lab'}, // saved before the column existed
      ]);
    });

    test('inactive facilities are not found; null / missing count as active',
        () async {
      final cubit = SearchCubit(FakeBuildings(), FakeRooms(), FakeIndoor(),
          FacilityRepository(unreachable, cache), Duration.zero);
      addTearDown(cubit.close);
      cubit.queryChanged('lab');
      await Future<void>.delayed(const Duration(seconds: 4));
      expect(cubit.state.status, SearchStatus.loaded);
      expect(ids(cubit.state.facilities)..sort(), [1, 3, 4]);
    });
  });
}
