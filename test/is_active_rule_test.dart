import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:um_ar_mobile_app/core/network/connectivity_service.dart';
import 'package:um_ar_mobile_app/data/local/offline_cache.dart';
import 'package:um_ar_mobile_app/data/repositories/building_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/floor_plan_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/indoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/survey_repository.dart';

/// One row for each shape `is_active` can take: ids 1 (true), 3 (null) and
/// 4 (column missing) are active; 2 (false) and 5 ('f') are not.
List<Map<String, dynamic>> shapes(Map<String, dynamic> Function(int id) row) => [
      {...row(1), 'is_active': true},
      {...row(2), 'is_active': false},
      {...row(3), 'is_active': null},
      row(4),
      {...row(5), 'is_active': 'f'},
    ];

void main() {
  group('no server query drops rows with a null is_active', () {
    // `.eq('is_active', true)` (or a raw `is_active=eq.true`) leaves out
    // null rows, which json_utils counts as active.
    final banned = RegExp(
        r'''(\.eq|\.filter|\.match)\(\s*['"]is_active['"]|is_active=eq\.''');

    test('lib/ has none', () {
      final offenders = <String>[];
      for (final f in Directory('lib').listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (lines[i].trimLeft().startsWith('//')) continue; // comments
          if (banned.hasMatch(lines[i])) offenders.add('${f.path}:${i + 1}');
        }
      }
      expect(offenders, isEmpty);
    });

    test('the check itself spots the old queries', () {
      expect(banned.hasMatch(".eq('is_active', true)"), isTrue);
      expect(banned.hasMatch('.eq( "is_active", true)'), isTrue);
      expect(banned.hasMatch("q = q.eq('is_active', true);"), isTrue);
      expect(banned.hasMatch("J.boolOr(m['is_active'], true)"), isFalse);
    });
  });

  group('every list applies the json_utils rule (offline copies)', () {
    late OfflineCache cache;
    // Nothing listens here, so every request fails and the saved copy is
    // used — the same rows the server would now send.
    final unreachable = SupabaseClient('http://127.0.0.1:9', 'test-key');

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      cache = OfflineCache(
        connectivity: ConnectivityService(probe: () async => false),
        networkTimeout: const Duration(seconds: 3),
      );
    });

    test('buildings', () async {
      await cache.save(
          BuildingRepository.cacheKey,
          shapes((id) =>
              {'id': id, 'name': 'B$id', 'lat': 7.06, 'lng': 125.59}));
      final list = await BuildingRepository(unreachable, cache).getBuildings();
      expect(list.map((b) => b.id), [1, 3, 4]);
    });

    test('building floors', () async {
      await cache.save(
          FloorPlanRepository.buildingCacheKey(9),
          shapes((id) =>
              {'id': id, 'building_id': 9, 'floor_number': id}));
      final floors =
          await FloorPlanRepository(unreachable, cache).getFloorsForBuilding(9);
      expect(floors.map((f) => f.id), [1, 3, 4]);
    });

    test('indoor edges', () async {
      await cache.save(
          IndoorNavigationRepository.edgesCacheKey('fp'),
          shapes((id) => {
                'id': '$id',
                'floor_plan_id': 'fp',
                'from_node': 'a',
                'to_node': 'b',
                'weight': 1,
              }));
      final edges = await IndoorNavigationRepository(unreachable, cache)
          .getEdgesForFloor('fp');
      expect(edges.map((e) => e.id), ['1', '3', '4']);
    });

    test('outdoor nodes and edges', () async {
      await cache.save(
          OutdoorNavigationRepository.nodesCacheKey,
          shapes((id) => {'id': 'n$id', 'lat': 7.06, 'lng': 125.59}));
      await cache.save(
          OutdoorNavigationRepository.edgesCacheKey,
          shapes((id) =>
              {'id': 'e$id', 'from_node': 'n1', 'to_node': 'n3', 'weight': 1}));
      final repo = OutdoorNavigationRepository(unreachable, cache);
      await repo.loadGraph();
      expect(repo.nodes.map((n) => n.id), ['n1', 'n3', 'n4']);
      expect(repo.edges.map((e) => e.id), ['e1', 'e3', 'e4']);
    });

    test('survey questions', () async {
      await cache.save(
          SurveyRepository.questionsCacheKey,
          shapes((id) => {
                'id': id,
                'question_number': id,
                'question_text': 'Question $id',
              }));
      final questions =
          await SurveyRepository(unreachable, cache).getQuestions();
      expect(questions.map((q) => q.questionNumber), [1, 3, 4]);
    });
  });
}
