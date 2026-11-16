import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/data/repositories/feedback_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/indoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_ar_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/survey_repository.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';
import 'package:um_ar_mobile_app/presentation/bloc/auth/auth_cubit.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/unity_ar_screen.dart';

import 'support/feedback_fakes.dart';
import 'support/unity_fakes.dart';
import 'support/visitor_fakes.dart';

class RowRecorder implements OutdoorNavigationRepository {
  final rows = <Map<String, dynamic>>[];
  @override
  Future<void> logNavigationRow(Map<String, dynamic> row) async => rows.add(row);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const arrived = 'You have arrived';
const entranceCode = 'UM_AR://5/entrance/E1';

void main() {
  late FeedbackWorld world;
  late RowRecorder trips;
  late List<int> indoorLoads;

  setUp(() async {
    await FeedbackWorld.resetPhone();
    world = FeedbackWorld();
    trips = RowRecorder();
    indoorLoads = [];
  });

  /// Opens the Unity screen for building 5; a room destination with [roomId].
  Future<void> open(
    WidgetTester tester,
    FakeUnityBridge unity, {
    String? roomId,
    Future<IndoorBuildingData> Function(int)? loadIndoor,
    IndoorBuildingData? building,
  }) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(unity.controller.close);

    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<void>(
                builder: (_) => UnityArScreen(
                  bridge: unity,
                  routePoints: const [
                    LatLng(7.066, 125.594),
                    LatLng(7.067, 125.595),
                  ],
                  routeNodeIds: const ['gate', 'lib'],
                  buildingId: '5',
                  destinationName: roomId == null ? 'Library' : 'Room $roomId',
                  destinationType: roomId == null ? 'building' : 'room',
                  destinationId: roomId ?? '5',
                  loadArNetwork: () async =>
                      const ArNetwork(nodes: [], edges: []),
                  loadIndoor: loadIndoor ??
                      (id) async {
                        indoorLoads.add(id);
                        return building ?? qrBuilding();
                      },
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
      GoRoute(path: '/survey', builder: (_, _) => const Text('survey')),
      GoRoute(path: '/map', builder: (_, _) => const Text('map')),
    ]);

    await tester.pumpWidget(MultiRepositoryProvider(
      providers: [
        RepositoryProvider<SurveyRepository>.value(value: world.survey),
        RepositoryProvider<FeedbackRepository>.value(value: world.feedback),
        RepositoryProvider<OutdoorNavigationRepository>.value(value: trips),
      ],
      child: BlocProvider<AuthCubit>.value(
        value: SeededAuthCubit(state: visitorState()),
        child: MaterialApp.router(routerConfig: router),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> unity(
      WidgetTester tester, FakeUnityBridge fake, Map<String, dynamic> m) async {
    fake.unity(m);
    await tester.pumpAndSettle();
  }

  group('ready', () {
    testWidgets('sends the pending route, and again after a restart',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      expect(fake.launches.single['type'], 'route');
      expect(fake.sent, isEmpty);

      await unity(tester, fake, {'type': 'ready'});
      await unity(tester, fake, {'type': 'ready'});

      expect(fake.sentTypes, ['route', 'route']);
      final route = fake.sent.first;
      expect([for (final n in route['nodes'] as List) n['id']], ['gate', 'lib']);
      expect(route['destinationName'], 'Library');
      expect(route['arriveRadiusMeters'], 8);
    });

    testWidgets('without Unity nothing is launched or sent', (tester) async {
      final fake = FakeUnityBridge(available: false);
      await open(tester, fake);

      await unity(tester, fake, {'type': 'ready'});

      expect(fake.launches, isEmpty);
      expect(fake.sent, isEmpty);
      expect(find.text('Continue in Camera AR'), findsOneWidget);
    });

    testWidgets('nothing is sent after the trip ended', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await unity(tester, fake, {'type': 'arrived'});

      await unity(tester, fake, {'type': 'ready'});

      expect(fake.sent, isEmpty);
    });
  });

  group('status', () {
    testWidgets('shows the distance left', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await unity(tester, fake, {
        'type': 'status',
        'lat': 7.0665,
        'lng': 125.5945,
        'accuracy': 5,
        'distance': 42.4,
      });

      expect(find.text('42m remaining'), findsOneWidget);
      expect(find.text(arrived), findsNothing);
    });

    testWidgets('within the arrival radius, a building trip arrives',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await unity(tester, fake, {'type': 'status', 'distance': 7.5});

      expect(find.text(arrived), findsOneWidget);
      expect(trips.rows.last['row_type'], 'end');
      expect(trips.rows.last['completed'], isTrue);
      expect(fake.stops, 1);
    });

    testWidgets('a status without a distance changes nothing', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await unity(tester, fake, {'type': 'status', 'distance': 'near'});

      expect(find.textContaining('remaining'), findsNothing);
      expect(find.text(arrived), findsNothing);
    });
  });

  group('room destination', () {
    testWidgets('the building is not the end: scan the entrance code',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, roomId: '101');

      await unity(tester, fake, {'type': 'status', 'distance': 3});
      await unity(tester, fake, {'type': 'arrived'});

      expect(find.text(arrived), findsNothing);
      expect(find.text(scanEntranceQrMessage), findsOneWidget);
      expect(fake.stops, 0);
    });

    testWidgets('the entrance code starts the indoor route; arrived ends it',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, roomId: '101');

      await unity(tester, fake, {'type': 'qr_scanned', 'value': entranceCode});

      expect(indoorLoads, [5]);
      expect(fake.sentTypes, ['indoor_route']);
      final indoor = fake.sent.single;
      expect([for (final n in indoor['nodes'] as List) n['id']],
          ['E1', 'H1', 'R101']);
      expect(indoor['metersPerPixel'], 0.04);
      expect(indoor['floorScaleCalibrated'], isTrue);
      expect(find.text('Indoor route from Main Entrance'), findsOneWidget);
      expect(find.text('Indoor AR guidance is on'), findsOneWidget);

      // Indoors, the outdoor radius never ends the trip.
      await unity(tester, fake, {'type': 'status', 'distance': 4});
      expect(find.text(arrived), findsNothing);

      // A restarted player gets the indoor route back.
      await unity(tester, fake, {'type': 'ready'});
      expect(fake.sentTypes, ['indoor_route', 'indoor_route']);

      await unity(tester, fake, {'type': 'arrived'});
      expect(find.text(arrived), findsOneWidget);
      expect(find.text('Room 101'), findsOneWidget);
      expect(trips.rows.last['completed'], isTrue);
    });

    testWidgets('an uncalibrated floor shows "about" distances',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake,
          roomId: '101',
          building: qrBuilding(
              firstFloor: const FloorPlanModel(
                  id: 50, buildingId: qrBuildingId, floorNumber: 1)));
      await unity(tester, fake, {'type': 'qr_scanned', 'value': entranceCode});

      await unity(tester, fake, {'type': 'status', 'distance': 12});

      expect(fake.sent.single['floorScaleCalibrated'], isFalse);
      expect(find.text('about 12m remaining'), findsOneWidget);
    });
  });

  group('qr_scanned', () {
    testWidgets('a code that is not an entrance code', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, roomId: '101');

      await unity(tester, fake,
          {'type': 'qr_scanned', 'value': 'https://example.com/promo'});

      expect(find.text(qrUnknownMessage), findsOneWidget);
      expect(indoorLoads, isEmpty);
      expect(fake.sent, isEmpty);
    });

    testWidgets('an entrance of another building', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, roomId: '101');

      await unity(tester, fake,
          {'type': 'qr_scanned', 'value': 'UM_AR://9/entrance/E1'});

      expect(find.text(qrOtherBuildingMessage), findsOneWidget);
      expect(indoorLoads, isEmpty);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a node of this building that is not an entrance',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, roomId: '101');

      await unity(tester, fake,
          {'type': 'qr_scanned', 'value': 'UM_AR://5/entrance/X1'});

      expect(find.text(qrNotEntranceMessage), findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a building with no plan', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake,
          roomId: '101',
          building: const IndoorBuildingData(
              floors: [], edgesByPlanId: {}, outdoorNodes: []));

      await unity(tester, fake, {'type': 'qr_scanned', 'value': entranceCode});

      expect(find.textContaining("Indoor directions aren't available"),
          findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a failed load says so', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake,
          roomId: '101', loadIndoor: (_) async => throw Exception('offline'));

      await unity(tester, fake, {'type': 'qr_scanned', 'value': entranceCode});

      expect(find.text(IndoorNavigationRepository.connectionErrorMessage),
          findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a building destination is told where the user is',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await unity(tester, fake, {'type': 'qr_scanned', 'value': entranceCode});

      expect(find.text(qrAtEntranceMessage('Main Entrance')), findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('Unity gone when the route is sent', (tester) async {
      final fake = FakeUnityBridge(delivers: false);
      await open(tester, fake, roomId: '101');

      await unity(tester, fake, {'type': 'qr_scanned', 'value': entranceCode});

      expect(find.text('Could not send the indoor route to AR.'),
          findsOneWidget);
    });
  });

  testWidgets('Realign sends realign', (tester) async {
    final fake = FakeUnityBridge();
    await open(tester, fake);

    await tester.tap(find.text('Realign'));
    await tester.pumpAndSettle();

    expect(fake.sentTypes, ['realign']);
  });
}
