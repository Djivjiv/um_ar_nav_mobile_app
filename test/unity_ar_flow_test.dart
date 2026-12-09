import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/data/repositories/feedback_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/indoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/survey_repository.dart';
import 'package:um_ar_mobile_app/domain/services/unity_ar_route.dart';
import 'package:um_ar_mobile_app/presentation/bloc/auth/auth_cubit.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/unity_ar_screen.dart';
import 'package:um_ar_mobile_app/presentation/widgets/arrival_feedback.dart';
import 'package:um_ar_mobile_app/presentation/widgets/feedback_comment_card.dart';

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

  /// Opens indoor AR for building 5: room [roomId] (101 by default), or the
  /// building itself when [toBuilding] is set.
  Future<void> open(
    WidgetTester tester,
    FakeUnityBridge unity, {
    String roomId = '101',
    bool toBuilding = false,
    String? startEntranceNodeId,
    String? startTestNodeId,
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
                  buildingId: '5',
                  destinationName: toBuilding ? 'Library' : 'Room $roomId',
                  destinationType: toBuilding ? 'building' : 'room',
                  destinationId: toBuilding ? '5' : roomId,
                  startEntranceNodeId: startEntranceNodeId,
                  startTestNodeId: startTestNodeId,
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

  Future<void> scan(WidgetTester tester, FakeUnityBridge fake,
          [String code = entranceCode]) =>
      unity(tester, fake, {'type': 'qr_scanned', 'value': code});

  group('start', () {
    testWidgets('opens Unity for indoor with no route, and asks for the QR',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      expect(fake.launches.single, isEmpty);
      expect(fake.sent, isEmpty);
      expect(find.text(scanEntranceQrMessage), findsOneWidget);
      // No trip until an entrance gives a route.
      expect(trips.rows, isEmpty);
    });

    testWidgets('without Unity nothing is launched or sent, and no camera AR',
        (tester) async {
      final fake = FakeUnityBridge(available: false);
      await open(tester, fake);

      await unity(tester, fake, {'type': 'ready'});
      await scan(tester, fake);

      expect(fake.launches, isEmpty);
      expect(fake.sent, isEmpty);
      expect(trips.rows, isEmpty);
      expect(find.text(unityUnavailableMessage), findsOneWidget);
      expect(find.text('Continue in Camera AR'), findsNothing);
    });
  });

  group('ready', () {
    testWidgets('before the QR code there is nothing to send', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await unity(tester, fake, {'type': 'ready'});

      expect(fake.sent, isEmpty);
    });

    testWidgets('after the QR code, a restarted player gets the indoor route',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);

      await unity(tester, fake, {'type': 'ready'});

      expect(fake.sentTypes, ['indoor_route', 'indoor_route']);
    });

    testWidgets('nothing is sent after the trip ended', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      await unity(tester, fake, {'type': 'arrived'});

      await unity(tester, fake, {'type': 'ready'});

      expect(fake.sentTypes, ['indoor_route']);
    });
  });

  testWidgets('no outdoor "route" message is ever sent', (tester) async {
    final fake = FakeUnityBridge();
    await open(tester, fake);
    await unity(tester, fake, {'type': 'ready'});
    await unity(tester, fake,
        {'type': 'status', 'lat': 7.0665, 'lng': 125.5945, 'distance': 3});
    await scan(tester, fake);
    await unity(tester, fake, {'type': 'ready'});
    await unity(tester, fake, {'type': 'arrived'});

    expect(fake.sentTypes, isNot(contains('route')));
    for (final m in fake.sent) {
      for (final n in (m['nodes'] as List? ?? const [])) {
        expect((n as Map).containsKey('lat'), isFalse);
        expect(n.containsKey('lng'), isFalse);
      }
    }
    for (final l in fake.launches) {
      expect(l, isNot(contains('nodes')));
    }
  });

  group('status', () {
    testWidgets('before the QR code it changes nothing', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await unity(tester, fake, {'type': 'status', 'distance': 3});

      expect(find.textContaining('remaining'), findsNothing);
      expect(find.text(arrived), findsNothing);
    });

    testWidgets('indoors it shows the distance left, and never arrives',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);

      await unity(tester, fake, {'type': 'status', 'distance': 4.2});

      expect(find.text('4m remaining'), findsOneWidget);
      expect(find.text(arrived), findsNothing);
      expect(fake.hides, 0);
    });

    testWidgets('a status without a distance changes nothing', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);

      await unity(tester, fake, {'type': 'status', 'distance': 'near'});

      expect(find.textContaining('remaining'), findsNothing);
    });

    testWidgets('an uncalibrated floor shows "about" distances',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake,
          building: qrBuilding(
              firstFloor: const FloorPlanModel(
                  id: 50, buildingId: qrBuildingId, floorNumber: 1)));
      await scan(tester, fake);

      await unity(tester, fake, {'type': 'status', 'distance': 12});

      expect(fake.sent.single['floorScaleCalibrated'], isFalse);
      expect(find.text('about 12m remaining'), findsOneWidget);
    });
  });

  group('arrived', () {
    testWidgets('before the QR code it is ignored', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await unity(tester, fake, {'type': 'arrived'});

      expect(find.text(arrived), findsNothing);
      expect(fake.hides, 0);
      expect(trips.rows, isEmpty);
    });

    testWidgets('after the indoor route it ends the trip', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);

      await unity(tester, fake, {'type': 'arrived'});

      expect(find.text(arrived), findsOneWidget);
      expect(find.text('Room 101'), findsOneWidget);
      expect(trips.rows.last['row_type'], 'end');
      expect(trips.rows.last['completed'], isTrue);
      expect(fake.hides, 1);
    });
  });

  group('qr_scanned', () {
    testWidgets('the entrance code sends the indoor route', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await scan(tester, fake);

      expect(indoorLoads, [5]);
      expect(fake.sentTypes, ['indoor_route']);
      final indoor = fake.sent.single;
      expect([for (final n in indoor['nodes'] as List) n['id']],
          ['E1', 'H1', 'R101']);
      expect(indoor['metersPerPixel'], 0.04);
      expect(indoor['floorScaleCalibrated'], isTrue);
      expect(find.text('Indoor route from Main Entrance'), findsOneWidget);
      expect(find.text('Indoor AR guidance is on'), findsOneWidget);
    });

    testWidgets('a code that is not an entrance code', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await scan(tester, fake, 'https://example.com/promo');

      expect(find.text(qrUnknownMessage), findsOneWidget);
      expect(indoorLoads, isEmpty);
      expect(fake.sent, isEmpty);
    });

    testWidgets('an entrance of another building', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await scan(tester, fake, 'UM_AR://9/entrance/E1');

      expect(find.text(qrOtherBuildingMessage), findsOneWidget);
      expect(indoorLoads, isEmpty);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a node of this building that is not an entrance',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);

      await scan(tester, fake, 'UM_AR://5/entrance/X1');

      expect(find.text(qrNotEntranceMessage), findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a building with no plan', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake,
          building: const IndoorBuildingData(
              floors: [], edgesByPlanId: {}, outdoorNodes: []));

      await scan(tester, fake);

      expect(find.textContaining("Indoor directions aren't available"),
          findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a failed load says so', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake,
          loadIndoor: (_) async => throw Exception('offline'));

      await scan(tester, fake);

      expect(find.text(IndoorNavigationRepository.connectionErrorMessage),
          findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('a building destination is told where the user is',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, toBuilding: true);

      await scan(tester, fake);

      expect(find.text(qrAtEntranceMessage('Main Entrance')), findsOneWidget);
      expect(fake.sent, isEmpty);
    });

    testWidgets('Unity gone when the route is sent', (tester) async {
      final fake = FakeUnityBridge(delivers: false);
      await open(tester, fake);

      await scan(tester, fake);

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

  group('exit (Unity hidden, never destroyed)', () {
    testWidgets('keeps the screen mounted and shows AR closed',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);

      await unity(tester, fake, {'type': 'exit'});

      expect(find.byType(UnityArScreen), findsOneWidget);
      expect(find.text(arClosedMessage), findsOneWidget);
      expect(find.text('Reopen AR'), findsOneWidget);
      expect(find.text('Back to route'), findsOneWidget);
      expect(find.text('Route to Room 101'), findsOneWidget);
      expect(fake.hides, 1);
      expect(fake.stops, 0);
      // The trip is still open: no end row.
      expect(trips.rows.map((r) => r['row_type']), ['start']);
    });

    testWidgets('reopen launches Unity, then sends clear then indoor_route',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      final route = fake.sent.single;
      await unity(tester, fake, {'type': 'exit'});
      fake.log.clear();

      await tester.tap(find.text('Reopen AR'));
      await tester.pumpAndSettle();

      expect(fake.log, ['launch', 'clear', 'indoor_route']);
      // The same route as before the exit.
      expect(fake.sent.last, route);
      expect(find.text(arClosedMessage), findsNothing);
      expect(find.text('Indoor AR guidance is on'), findsOneWidget);
    });

    testWidgets('the trip survives exit and reopen, then arrives once',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      await unity(tester, fake, {'type': 'exit'});
      await tester.tap(find.text('Reopen AR'));
      await tester.pumpAndSettle();

      await unity(tester, fake, {'type': 'arrived'});

      expect(find.text(arrived), findsOneWidget);
      expect(trips.rows.map((r) => r['row_type']), ['start', 'end']);
      expect(trips.rows.last['completed'], isTrue);
      expect(trips.rows.last['reroute_count'], 0);
    });

    testWidgets('exit before the QR code: reopen just shows Unity again',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await unity(tester, fake, {'type': 'exit'});

      await tester.tap(find.text('Reopen AR'));
      await tester.pumpAndSettle();

      expect(fake.launches, hasLength(2));
      expect(fake.sent, isEmpty);
      expect(find.text(scanEntranceQrMessage), findsOneWidget);
    });

    testWidgets('Back to route leaves AR: hidden, trip abandoned',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      await unity(tester, fake, {'type': 'exit'});

      await tester.tap(find.text('Back to route'));
      await tester.pumpAndSettle();

      expect(find.byType(UnityArScreen), findsNothing);
      expect(fake.stops, 0);
      expect(trips.rows.last['row_type'], 'end');
      expect(trips.rows.last['completed'], isFalse);
    });

    testWidgets('a Unity still alive from an earlier visit is cleared, and '
        'a chosen entrance is sent without waiting for ready', (tester) async {
      final fake = FakeUnityBridge(running: true);
      await open(tester, fake, startEntranceNodeId: 'E1');

      expect(fake.log, ['launch', 'clear', 'indoor_route']);
    });
  });

  group('trip log (navigation_sessions)', () {
    Map<String, dynamic> start() =>
        trips.rows.singleWhere((r) => r['row_type'] == 'start');
    Map<String, dynamic> end() =>
        trips.rows.singleWhere((r) => r['row_type'] == 'end');

    testWidgets('starts with the route: entrance node, room id, metres, steps',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);

      final s = start();
      expect(s['mode'], 'ar');
      expect(s['from_node'], 'E1');
      expect(s['to_node'], '101');
      expect(s['from_name'], 'Main Entrance');
      expect(s['to_name'], 'Room 101');
      // E1 → H1 → R101: 200 px at 0.04 m/px, one turn.
      expect(s['distance_meters'], closeTo(8, 1e-9));
      expect(s['total_steps'], 2);
      expect(s['trip_id'], isNotNull);
      expect(s['started_at'], isNotNull);
    });

    testWidgets('a two-floor route counts every floor', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, roomId: '201');
      await scan(tester, fake);

      expect(start()['to_node'], '201');
      expect(start()['distance_meters'], closeTo(18, 1e-9));
      expect(start()['total_steps'], 3);
    });

    testWidgets('arrival: every column the evaluation reads is filled',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      await unity(tester, fake, {'type': 'status', 'distance': 6});
      await unity(tester, fake, {'type': 'arrived'});

      final e = end();
      for (final column in [
        'trip_id',
        'row_type',
        'mode',
        'completed',
        'completed_manually',
        'duration_seconds',
        'error_count',
        'reroute_count',
        'total_steps',
        'off_route_tracked',
        'from_name',
        'to_name',
        'distance_meters',
        'started_at',
        'completed_at',
      ]) {
        expect(e[column], isNotNull, reason: column);
      }
      expect(e['trip_id'], start()['trip_id']);
      expect(e['completed'], isTrue);
      expect(e['completed_manually'], isFalse);
      expect(e['duration_seconds'], isA<int>());
      expect(e['error_count'], 0);
      expect(e['reroute_count'], 0);
      expect(e['total_steps'], 2);
      expect(e['off_route_tracked'], isTrue);
      expect(e['from_node'], 'E1');
      expect(e['to_node'], '101');
    });

    testWidgets('walking away from the room counts off-route events',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      // Closest 6 m; 11 m is 5 m further (more than 4): one event. Back to
      // 7 m (within 2 m) ends it; 12 m again is a second event.
      for (final d in [10, 8, 6, 11, 12, 7, 12]) {
        await unity(tester, fake, {'type': 'status', 'distance': d});
      }
      await unity(tester, fake, {'type': 'arrived'});

      expect(end()['error_count'], 2);
      expect(end()['reroute_count'], 0);
      expect(end()['off_route_tracked'], isTrue);
    });

    testWidgets('no status from Unity: off-route was not tracked',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      await unity(tester, fake, {'type': 'arrived'});

      expect(end()['off_route_tracked'], isFalse);
      expect(end()['error_count'], 0);
    });

    testWidgets('a new entrance mid-trip is a reroute, in the same trip',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);
      await scan(tester, fake);
      await unity(tester, fake, {'type': 'arrived'});

      expect(trips.rows.where((r) => r['row_type'] == 'start'), hasLength(1));
      expect(end()['reroute_count'], 1);
      expect(end()['error_count'], 1);
      expect(end()['from_node'], 'E1');
      expect(fake.sentTypes, ['indoor_route', 'indoor_route']);
    });

    testWidgets('leaving before arrival logs an abandoned trip',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      expect(end()['completed'], isFalse);
      expect(end()['duration_seconds'], isA<int>());
    });

    testWidgets('a refused code starts no trip', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake);
      await scan(tester, fake, 'UM_AR://5/entrance/X1');

      expect(trips.rows, isEmpty);
    });
  });

  group('TEMPORARY test start node', () {
    testWidgets('starts at the chosen node and sends the same indoor_route',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, startTestNodeId: 'X1');

      expect(find.text('Indoor route from Corner (…X1)'), findsOneWidget);
      // Not logged: no navigation_sessions row.
      expect(trips.rows, isEmpty);

      await unity(tester, fake, {'type': 'ready'});

      expect(fake.sentTypes, ['indoor_route']);
      final sent = fake.sent.single;
      final nodes = sent['nodes'] as List;
      expect([for (final n in nodes) (n as Map)['id']], ['X1', 'H1', 'R101']);
      // Same JSON keys as the entrance flow.
      final viaQr = planEntranceIndoorRoute(
        qr: parseEntranceQr(entranceCode)!,
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '101',
        destinationName: 'Room 101',
      ).route!.toJson();
      expect(sent.keys.toSet(), viaQr.keys.toSet());
      expect((nodes.first as Map).keys.toSet(),
          ((viaQr['nodes'] as List).first as Map).keys.toSet());
    });

    testWidgets(
        'never writes navigation_sessions, arrives with no survey or comment',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, startTestNodeId: 'X1', roomId: '201');
      await unity(tester, fake, {'type': 'ready'});
      await unity(tester, fake, {'type': 'status', 'distance': 12.0});
      // Remaining distance grows well past the off-route threshold.
      await unity(tester, fake, {'type': 'status', 'distance': 30.0});
      // The distance left still shows.
      expect(find.textContaining('remaining'), findsOneWidget);

      await unity(tester, fake, {'type': 'arrived'});

      // The arrival screen still works…
      expect(find.text(arrived), findsOneWidget);
      expect(find.text(testTripNotLoggedMessage), findsOneWidget);
      expect(find.text('Return to Map'), findsOneWidget);
      expect(fake.hides, greaterThan(0));
      // …with no survey prompt or comment card tied to a session row.
      expect(find.byType(ArrivalFeedback), findsNothing);
      expect(find.text('Rate your experience'), findsNothing);
      expect(find.byType(FeedbackCommentCard), findsNothing);

      // Leaving writes no "abandoned" end row either.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(trips.rows, isEmpty);
    });

    testWidgets('leaving before arrival writes nothing', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, startTestNodeId: 'X1');
      await unity(tester, fake, {'type': 'ready'});
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(trips.rows, isEmpty);
    });
  });

  group('Choose my entrance', () {
    testWidgets('plans at once and sends on ready: same route as the QR',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, startEntranceNodeId: 'E1');

      expect(fake.sent, isEmpty);
      expect(find.text('Indoor route from Main Entrance'), findsOneWidget);
      expect(trips.rows.single['from_node'], 'E1');

      await unity(tester, fake, {'type': 'ready'});

      expect(fake.sentTypes, ['indoor_route']);
      final viaQr = planEntranceIndoorRoute(
        qr: parseEntranceQr(entranceCode)!,
        data: qrBuilding(),
        destinationType: 'room',
        destinationId: '101',
        destinationName: 'Room 101',
      ).route!;
      expect(fake.sent.single, viaQr.toJson());
    });

    testWidgets('Unity ready before the plan: sent as soon as it is planned',
        (tester) async {
      final fake = FakeUnityBridge();
      final data = Completer<IndoorBuildingData>();
      await open(tester, fake,
          startEntranceNodeId: 'E1', loadIndoor: (_) => data.future);

      await unity(tester, fake, {'type': 'ready'});
      expect(fake.sent, isEmpty);

      data.complete(qrBuilding());
      await tester.pumpAndSettle();

      expect(fake.sentTypes, ['indoor_route']);
    });

    testWidgets('then arrives and logs like a scanned trip', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, startEntranceNodeId: 'E1', roomId: '201');
      await unity(tester, fake, {'type': 'ready'});
      await unity(tester, fake, {'type': 'arrived'});

      expect(find.text(arrived), findsOneWidget);
      final e = trips.rows.last;
      expect(e['row_type'], 'end');
      expect(e['completed'], isTrue);
      expect(e['from_node'], 'E1');
      expect(e['to_node'], '201');
      expect(e['total_steps'], 3);
    });

    testWidgets('a node that is not an entrance: says so, sends nothing',
        (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, startEntranceNodeId: 'X1');
      await unity(tester, fake, {'type': 'ready'});

      expect(find.text(qrNotEntranceMessage), findsOneWidget);
      expect(fake.sent, isEmpty);
      expect(trips.rows, isEmpty);
    });

    testWidgets('the QR code still works after choosing', (tester) async {
      final fake = FakeUnityBridge();
      await open(tester, fake, startEntranceNodeId: 'X1');

      await scan(tester, fake);

      expect(fake.sentTypes, ['indoor_route']);
      expect(trips.rows.single['from_node'], 'E1');
    });
  });
}
