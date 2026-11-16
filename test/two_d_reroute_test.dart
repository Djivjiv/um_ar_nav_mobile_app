import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:um_ar_mobile_app/core/utils/navigation_phase_manager.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_node_model.dart';
import 'package:um_ar_mobile_app/data/repositories/feedback_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/survey_repository.dart';
import 'package:um_ar_mobile_app/presentation/bloc/auth/auth_cubit.dart';
import 'package:um_ar_mobile_app/presentation/bloc/navigation/outdoor_nav_cubit.dart';
import 'package:um_ar_mobile_app/presentation/screens/navigation/multi_phase_nav_screen.dart';

import 'support/feedback_fakes.dart';
import 'support/visitor_fakes.dart';

/// a — b — c (Library entrance); `side` leads only into a, and `island`
/// is connected to nothing. Records the trip rows the screen logs.
class FakeRepo implements OutdoorNavigationRepository {
  final rows = <Map<String, dynamic>>[];
  bool _loaded = false;

  static const allNodes = [
    OutdoorNodeModel(id: 'a', lat: 7.0660, lng: 125.5940, name: 'Gate'),
    OutdoorNodeModel(id: 'b', lat: 7.0665, lng: 125.5945),
    OutdoorNodeModel(
        id: 'c', lat: 7.0670, lng: 125.5950, buildingId: 1, isEntrance: true),
    OutdoorNodeModel(id: 'side', lat: 7.0652, lng: 125.5932),
    OutdoorNodeModel(id: 'island', lat: 7.0700, lng: 125.6000),
  ];
  static const allEdges = [
    OutdoorEdgeModel(id: 'ab', fromNode: 'a', toNode: 'b', weight: 70),
    OutdoorEdgeModel(id: 'bc', fromNode: 'b', toNode: 'c', weight: 70),
    OutdoorEdgeModel(id: 'sa', fromNode: 'side', toNode: 'a', weight: 110),
  ];

  @override
  List<OutdoorNodeModel> get nodes => _loaded ? allNodes : const [];
  @override
  List<OutdoorEdgeModel> get edges => _loaded ? allEdges : const [];
  @override
  bool get isLoaded => _loaded;
  @override
  Future<void> loadGraph({bool forceRefresh = false}) async => _loaded = true;

  @override
  OutdoorNodeModel? nearestNode(double lat, double lng) {
    OutdoorNodeModel? best;
    var bestD = double.infinity;
    for (final n in nodes) {
      final d = (n.lat - lat) * (n.lat - lat) + (n.lng - lng) * (n.lng - lng);
      if (d < bestD) {
        bestD = d;
        best = n;
      }
    }
    return best;
  }

  @override
  Future<void> logNavigationRow(Map<String, dynamic> row) async => rows.add(row);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// GPS fixes sent by the test.
class FakeGps extends GeolocatorPlatform {
  final fixes = StreamController<Position>.broadcast();

  void send(LatLng p) => fixes.add(Position(
        latitude: p.latitude,
        longitude: p.longitude,
        timestamp: DateTime.utc(2026, 11, 10),
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      ));

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) =>
      fixes.stream;
}

/// Beside node `side`, about 90 m from the a—b—c walkway.
const nearSide = LatLng(7.06521, 125.59321);

/// Beside the unconnected node: off route, and no way back from there.
const nearIsland = LatLng(7.07001, 125.60001);

/// On the walkway, by node b.
const onRoute = LatLng(7.06651, 125.59451);

void main() {
  final realGps = GeolocatorPlatform.instance;
  late FakeGps gps;
  late FakeRepo repo;
  late OutdoorNavCubit cubit;
  late FeedbackWorld world;

  setUp(() async {
    await FeedbackWorld.resetPhone();
    world = FeedbackWorld();
    gps = FakeGps();
    GeolocatorPlatform.instance = gps;
    repo = FakeRepo();
    cubit = OutdoorNavCubit(repo);
    await cubit.findRouteBetween(
        fromNodeId: 'a', toNodeId: 'c', fromName: 'Gate', toName: 'Library');
  });

  tearDown(() async {
    GeolocatorPlatform.instance = realGps;
    await gps.fixes.close();
    await cubit.close();
  });

  Future<void> pumpTrip(WidgetTester tester,
      {List<NavigationPhase> phases = const [
        NavigationPhase.outdoorNavigation,
        NavigationPhase.arrived,
      ]}) async {
    await tester.pumpWidget(MultiRepositoryProvider(
      providers: [
        RepositoryProvider<OutdoorNavigationRepository>.value(value: repo),
        RepositoryProvider<SurveyRepository>.value(value: world.survey),
        RepositoryProvider<FeedbackRepository>.value(value: world.feedback),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider.value(value: cubit),
          BlocProvider<AuthCubit>.value(
              value: SeededAuthCubit(state: visitorState())),
        ],
        child: MaterialApp(
          home: MultiPhaseNavScreen(
            navigationRoute: NavigationRoute(
              from: const {'type': 'building', 'id': '2', 'name': 'Gate'},
              to: const {'type': 'building', 'id': '1', 'name': 'Library'},
              toName: 'Library',
              destBuildingName: 'Library',
              outdoorPath: cubit.state.path,
              phases: phases,
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> fix(WidgetTester tester, LatLng p) async {
    gps.send(p);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Leaves the screen and returns the trip's end row.
  Future<Map<String, dynamic>> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    // The map's tile requests leave timers behind.
    await tester.pump(const Duration(minutes: 1));
    return repo.rows.lastWhere((r) => r['row_type'] == 'end');
  }

  testWidgets('off route: the banner offers Re-route; on route it does not',
      (tester) async {
    await pumpTrip(tester);
    await fix(tester, onRoute);
    expect(find.text("You're off the route"), findsNothing);

    await fix(tester, nearSide);
    expect(find.text("You're off the route"), findsOneWidget);
    expect(find.text('Re-route'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('Re-route recomputes from the nearest node, like AR, and is '
      'counted in the trip log', (tester) async {
    await pumpTrip(tester);
    await fix(tester, nearSide);
    await tester.tap(find.text('Re-route'));
    await tester.pump(const Duration(milliseconds: 500));

    expect(cubit.state.pathNodeIds, ['side', 'a', 'b', 'c']);
    expect(find.text("You're off the route"), findsNothing);

    // Off the NEW route is a new deviation, measured against the new path:
    // being at `side` is now on it.
    await fix(tester, nearSide);
    expect(find.text("You're off the route"), findsNothing);

    final end = await leave(tester);
    expect(end['reroute_count'], 1);
    expect(end['off_route_tracked'], isTrue);
  });

  testWidgets('a failed Re-route says so and is not counted', (tester) async {
    await pumpTrip(tester);
    await fix(tester, nearIsland);
    await tester.tap(find.text('Re-route'));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text("You're off the route"), findsOneWidget);
    expect(cubit.state.error, isNotNull);
    expect(find.text(cubit.state.error!), findsOneWidget);
    // The old route stays on screen.
    expect(cubit.state.pathNodeIds, ['a', 'b', 'c']);
    final end = await leave(tester);
    expect(end['reroute_count'], 0);
  });

  testWidgets('"I have arrived" asks first, then ends the trip as manual',
      (tester) async {
    await pumpTrip(tester);
    expect(find.text('I have arrived'), findsOneWidget);

    await tester.tap(find.text('I have arrived'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Have you arrived?'), findsOneWidget);
    await tester.tap(find.text('Not yet'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(repo.rows.where((r) => r['row_type'] == 'end'), isEmpty);

    await tester.tap(find.text('I have arrived'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(TextButton, 'I have arrived').last);
    await tester.pump(const Duration(milliseconds: 300));

    final end = repo.rows.lastWhere((r) => r['row_type'] == 'end');
    expect(end['completed'], isTrue);
    expect(end['completed_manually'], isTrue);
    await leave(tester);
  });

  testWidgets('a trip that continues indoors has no outdoor "I have arrived"',
      (tester) async {
    await pumpTrip(tester, phases: const [
      NavigationPhase.outdoorNavigation,
      NavigationPhase.indoorNavigation,
      NavigationPhase.arrived,
    ]);
    expect(find.text('I have arrived'), findsNothing);
    await leave(tester);
  });
}
