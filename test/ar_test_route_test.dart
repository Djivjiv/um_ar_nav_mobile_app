import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:um_ar_mobile_app/core/config/ar_nav_config.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_node_model.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/domain/services/ar_test_route.dart';
import 'package:um_ar_mobile_app/presentation/bloc/navigation/outdoor_nav_cubit.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/ar_screen.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/unity_ar_test_screen.dart';
import 'package:um_ar_mobile_app/presentation/widgets/route_start_picker.dart';

import 'support/unity_fakes.dart';

const here = LatLng(7.0670, 125.5950);

/// The AR tab needs a nav cubit; this graph is never loaded by the test
/// route (any read would throw).
class NoGraph implements OutdoorNavigationRepository {
  @override
  List<OutdoorNodeModel> get nodes => throw StateError('graph read');
  @override
  List<OutdoorEdgeModel> get edges => throw StateError('graph read');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('the test route', () {
    final route = buildArTestRoute(here);
    const distance = Distance();

    test('three points labelled Test 1, Test 2 and Test 3', () {
      expect(route.nodes.map((n) => n.label), ['Test 1', 'Test 2', 'Test 3']);
      expect(route.nodes.map((n) => n.id), ['test_1', 'test_2', 'test_3']);
      expect(route.destinationName, 'Test 3');
      expect(route.arriveRadiusMeters, ArNavConfig.defaultArrivalRadiusMeters);
    });

    test('about 10, 20 and 30 m from the phone, due north', () {
      for (final (i, n) in route.nodes.indexed) {
        final p = LatLng(n.lat, n.lng);
        expect(distance.as(LengthUnit.Meter, here, p),
            closeTo(arTestRouteMeters[i], 0.5));
        expect(n.lat, greaterThan(here.latitude));
        // Due north: the longitude does not move.
        expect(n.lng, closeTo(here.longitude, 1e-9));
      }
      expect(arTestRouteMeters, [10, 20, 30]);
    });

    test('the same JSON a real route sends', () {
      final json = jsonDecode(route.toJsonString()) as Map<String, dynamic>;
      expect(json.keys,
          ['type', 'nodes', 'destinationName', 'arriveRadiusMeters']);
      expect(json['type'], 'route');
      expect((json['nodes'] as List).first.keys, ['id', 'lat', 'lng', 'label']);
    });
  });

  group('the test screen', () {
    Future<FakeUnityBridge> open(WidgetTester tester,
        {bool available = true, LatLng? at = here}) async {
      final bridge = FakeUnityBridge(available: available);
      // No repositories and no Supabase: any database read or write fails.
      await tester.pumpWidget(MaterialApp(
        home: UnityArTestScreen(bridge: bridge, locate: () async => at),
      ));
      await tester.pumpAndSettle();
      return bridge;
    }

    testWidgets('starts Unity with the route, then sends it on ready',
        (tester) async {
      final bridge = await open(tester);
      final route = buildArTestRoute(here);

      expect(bridge.launches.single, route.toJson());
      expect(bridge.sent, isEmpty);

      bridge.unity({'type': 'ready'});
      await tester.pumpAndSettle();

      expect(bridge.sentTypes, ['route']);
      expect(bridge.sent.single, jsonDecode(route.toJsonString()));
      expect(find.text('ready'), findsOneWidget);
      expect(find.text('sent route (3 points)'), findsOneWidget);
    });

    testWidgets("shows Unity's status and arrived messages", (tester) async {
      final bridge = await open(tester);
      bridge.unity({'type': 'ready'});
      bridge.unity({
        'type': 'status',
        'lat': 7.06705,
        'lng': 125.595,
        'accuracy': 4,
        'distance': 21.5,
      });
      bridge.unity({'type': 'arrived', 'destination': 'Test 3'});
      await tester.pumpAndSettle();

      expect(
          find.text('status: 21.5 m left · accuracy 4.0 m · '
              '7.067050, 125.595000'),
          findsOneWidget);
      expect(find.text('arrived: Test 3'), findsOneWidget);
      expect(find.text('Test 1: 10 m north · 7.067090, 125.595000'),
          findsOneWidget);
    });

    testWidgets('closes the Unity player on the way out', (tester) async {
      final bridge = await open(tester);
      await tester.pumpWidget(const SizedBox());
      expect(bridge.stops, 1);
    });

    testWidgets('no GPS fix: says so and sends nothing', (tester) async {
      final bridge = await open(tester, at: null);
      expect(find.text(noLocationReason), findsOneWidget);
      expect(bridge.launches, isEmpty);
      expect(bridge.sent, isEmpty);
    });

    testWidgets('no Unity in the build: says so and sends nothing',
        (tester) async {
      final bridge = await open(tester, available: false);
      expect(find.textContaining("Unity AR isn't in this build"),
          findsOneWidget);
      expect(bridge.launches, isEmpty);
      bridge.unity({'type': 'ready'});
      await tester.pumpAndSettle();
      expect(bridge.sent, isEmpty);
    });
  });

  group('the AR tab button', () {
    const channel = MethodChannel('com.um.arnav/unity');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // No Unity, so no permission dialog before the test screen.
    setUp(() => messenger.setMockMethodCallHandler(channel, (_) async => false));
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> pump(WidgetTester tester, {bool show = true}) async {
      final nav = OutdoorNavCubit(NoGraph());
      addTearDown(nav.close);
      await tester.pumpWidget(BlocProvider.value(
        value: nav,
        child: MaterialApp(home: ArScreen(showTestRoute: show)),
      ));
    }

    testWidgets('debug build: shown, and opens the test screen',
        (tester) async {
      await pump(tester);
      expect(find.text(arTestRouteLabel), findsOneWidget);
      await tester.tap(find.text(arTestRouteLabel));
      await tester.pumpAndSettle();
      expect(find.byType(UnityArTestScreen), findsOneWidget);
    });

    testWidgets('hidden when turned off', (tester) async {
      await pump(tester, show: false);
      expect(find.text(arTestRouteLabel), findsNothing);
    });

    test('release builds: guarded by kDebugMode itself', () {
      final screen =
          File('lib/presentation/screens/ar/ar_screen.dart').readAsStringSync();
      expect(screen, contains('if (kDebugMode && showTestRoute)'));
      // The only way into the test screen is that button.
      final users = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) =>
              f.path.endsWith('.dart') &&
              f.readAsStringSync().contains('UnityArTestScreen('))
          .map((f) => f.uri.pathSegments.last)
          .toSet();
      expect(users, {'ar_screen.dart', 'unity_ar_test_screen.dart'});
    });

    test('the test route touches no database and no real route code', () {
      final screen = File(
              'lib/presentation/screens/ar/unity_ar_test_screen.dart')
          .readAsStringSync();
      for (final banned in [
        'Repository',
        'Supabase',
        'NavigationSessionLogger',
        'context.read',
        'OutdoorNavCubit',
      ]) {
        expect(screen, isNot(contains(banned)), reason: banned);
      }
    });
  });
}
