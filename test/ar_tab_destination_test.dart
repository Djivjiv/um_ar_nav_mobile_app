import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/core/utils/indoor_entrance.dart';
import 'package:um_ar_mobile_app/data/models/building_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_node_model.dart';
import 'package:um_ar_mobile_app/data/models/room_model.dart';
import 'package:um_ar_mobile_app/data/repositories/building_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/facility_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/indoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/room_repository.dart';
import 'package:um_ar_mobile_app/presentation/bloc/navigation/outdoor_nav_cubit.dart';
import 'package:um_ar_mobile_app/presentation/bloc/search/search_cubit.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/ar_screen.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/indoor_ar_data.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/test_start_node_picker.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/unity_ar_screen.dart';
import 'package:um_ar_mobile_app/presentation/widgets/route_info_panel.dart';
import 'package:um_ar_mobile_app/services/ar_permissions.dart';

import 'support/unity_fakes.dart';

const buildingId = 5;
const hallLat = 7.0670;
const hallLng = 125.5950;

const hall = BuildingModel(
  id: buildingId,
  name: 'Annex Hall',
  lat: hallLat,
  lng: hallLng,
  description: ['The building'],
);

class FakeOutdoor implements OutdoorNavigationRepository {
  @override
  final List<OutdoorNodeModel> nodes = const [
    OutdoorNodeModel(id: 'a', lat: 7.0640, lng: hallLng),
    OutdoorNodeModel(id: 'b', lat: 7.0655, lng: hallLng),
  ];
  @override
  final List<OutdoorEdgeModel> edges = const [
    OutdoorEdgeModel(id: 'ab', fromNode: 'a', toNode: 'b'),
  ];
  @override
  bool get isLoaded => true;
  @override
  Future<void> loadGraph({bool forceRefresh = false}) async {}
  @override
  OutdoorNodeModel? nearestNode(double lat, double lng) => nodes.first;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Camera and location already allowed: no permission dialog.
class AllowedPermissions extends ArPermissions {
  const AllowedPermissions();
  @override
  Future<ArPermission> camera() async => ArPermission.granted;
  @override
  Future<ArPermission> location() async => ArPermission.granted;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const unity = MethodChannel('com.um.arnav/unity');
  const unityEvents = EventChannel('com.um.arnav/unity_events');
  final realPermissions = ArPermissions.instance;
  late List<MethodCall> unityCalls;

  void unityInstalled(bool installed) {
    messenger.setMockMethodCallHandler(unity, (call) async {
      unityCalls.add(call);
      return installed;
    });
  }

  setUp(() {
    unityCalls = [];
    ArPermissions.instance = const AllowedPermissions();
    unityInstalled(true);
    messenger.setMockStreamHandler(
        unityEvents, MockStreamHandler.inline(onListen: (_, _) {}));
  });
  tearDown(() {
    ArPermissions.instance = realPermissions;
    messenger.setMockMethodCallHandler(unity, null);
    messenger.setMockStreamHandler(unityEvents, null);
  });

  OutdoorNavCubit cubit() => OutdoorNavCubit(FakeOutdoor());

  Future<void> routeTo(OutdoorNavCubit nav, String? type, String? id) =>
      nav.findRouteBetween(
        fromNodeId: 'a',
        toNodeId: 'b',
        fromName: 'Gate',
        toName: 'Destination',
        toType: type,
        toId: id,
        toBuildingId: buildingId,
      );

  SearchCubit search(BuildContext _) => SearchCubit(SearchBuildings(),
      SearchRooms(), SearchIndoor(), SearchFacilities(), Duration.zero);

  Future<void> showTab(WidgetTester tester, OutdoorNavCubit nav,
      {IndoorLoader? loadIndoor, bool allowTestStartNode = false}) async {
    await tester.pumpWidget(BlocProvider<OutdoorNavCubit>.value(
      value: nav,
      child: MaterialApp(
        home: ArScreen(
          loadIndoor: loadIndoor ?? (_) async => qrBuilding(),
          createSearch: search,
          allowTestStartNode: allowTestStartNode,
        ),
      ),
    ));
    await tester.pump();
  }

  ElevatedButton button(WidgetTester tester, String label) =>
      tester.widget(find.ancestor(
          of: find.text(label), matching: find.byType(ElevatedButton)));

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  UnityArScreen unityScreen(WidgetTester tester) =>
      tester.widget<UnityArScreen>(find.byType(UnityArScreen));

  group('the route remembers the place picked', () {
    test('a room', () async {
      final nav = cubit();
      await routeTo(nav, 'room', '7');

      expect(nav.state.to?.placeType, 'room');
      expect(nav.state.to?.placeId, '7');
      expect(nav.state.to?.placeBuildingId, buildingId);
    });

    test('a re-route keeps it', () async {
      final nav = cubit();
      await routeTo(nav, 'facility', '9');

      await nav.rerouteFrom(hall.location!);

      expect(nav.state.to?.placeType, 'facility');
      expect(nav.state.to?.placeId, '9');
      expect(nav.state.to?.placeBuildingId, buildingId);
    });

    test('clearing the route forgets it', () async {
      final nav = cubit();
      await routeTo(nav, 'room', '7');

      nav.clearRoute();

      expect(nav.state.to, isNull);
    });

    test('the Map tab hands it over', () {
      final map =
          File('lib/presentation/screens/map/map_screen.dart').readAsStringSync();

      expect(map, contains("toType: to['type']?.toString()"));
      expect(map, contains("toId: to['id']?.toString()"));
      expect(map, contains('toBuildingId: toBuildingId'));
    });
  });

  group('the AR tab: destination', () {
    testWidgets('no route and nothing picked: both starts are off',
        (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await showTab(tester, nav);

      expect(button(tester, scanEntranceQrLabel).onPressed, isNull);
      expect(button(tester, chooseEntranceLabel).onPressed, isNull);
      expect(find.text(indoorArNeedsRoomMessage), findsOneWidget);
      expect(find.text(chooseDestinationLabel), findsOneWidget);
    });

    testWidgets('a building route is not a destination for indoor AR',
        (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'building', '$buildingId');
      await showTab(tester, nav);

      expect(button(tester, scanEntranceQrLabel).onPressed, isNull);
    });

    testWidgets('a room picked by search, with no route planned',
        (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await showTab(tester, nav);

      await tester.tap(find.text(chooseDestinationLabel));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '301');
      await tester.pumpAndSettle();
      expect(find.text('Room 301'), findsOneWidget);
      // Buildings are not offered: indoor AR needs a room or facility.
      expect(find.text('Annex Hall'), findsNothing);

      await tester.tap(find.text('Room 301'));
      await tester.pumpAndSettle();

      expect(find.text('Room 301'), findsOneWidget);
      expect(find.text(changeDestinationLabel), findsOneWidget);
      await tester.tap(find.text(scanEntranceQrLabel));
      await tester.pumpAndSettle();

      final screen = unityScreen(tester);
      expect(screen.buildingId, '$buildingId');
      expect(screen.destinationType, 'room');
      expect(screen.destinationId, '7');
      expect(screen.destinationName, 'Room 301');
      expect(screen.startEntranceNodeId, isNull);
      await close(tester);
    });

    testWidgets('a facility picked by search', (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await showTab(tester, nav);

      await tester.tap(find.text(chooseDestinationLabel));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'clinic');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clinic'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(scanEntranceQrLabel));
      await tester.pumpAndSettle();

      expect(unityScreen(tester).destinationType, 'facility');
      expect(unityScreen(tester).destinationId, '9');
      await close(tester);
    });

    testWidgets('a picked place wins over the route', (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'facility', '9');
      await showTab(tester, nav);

      await tester.tap(find.text(changeDestinationLabel));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '301');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Room 301'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(scanEntranceQrLabel));
      await tester.pumpAndSettle();

      expect(unityScreen(tester).destinationId, '7');
      await close(tester);
    });

    testWidgets("the Map tab's room route still works", (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '7');
      await showTab(tester, nav);

      await tester.tap(find.text(scanEntranceQrLabel));
      await tester.pumpAndSettle();

      expect(unityScreen(tester).destinationType, 'room');
      expect(unityScreen(tester).destinationId, '7');
      expect(unityCalls.map((c) => c.method),
          containsAllInOrder(['isUnityAvailable', 'startIndoorNavigation']));
      expect(unityCalls.map((c) => c.method),
          isNot(contains('startOutdoorNavigation')));
      await close(tester);
    });
  });

  group('the AR tab: start', () {
    testWidgets('Choose my entrance lists the linked entrances, no QR',
        (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '101');
      await showTab(tester, nav);

      await tester.tap(find.text(chooseEntranceLabel));
      await tester.pumpAndSettle();
      expect(find.text(chooseEntranceTitle), findsOneWidget);
      expect(find.text('Main Entrance'), findsOneWidget);

      await tester.tap(find.text('Main Entrance'));
      await tester.pumpAndSettle();

      expect(unityScreen(tester).startEntranceNodeId, 'E1');
      expect(unityScreen(tester).destinationId, '101');
      await close(tester);
    });

    testWidgets('TEMPORARY test start: hidden when the flag is false',
        (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '101');
      await showTab(tester, nav, allowTestStartNode: false);

      await tester.tap(find.text(chooseEntranceLabel));
      await tester.pumpAndSettle();
      expect(find.text('Main Entrance'), findsOneWidget);
      expect(find.text(testStartNodeLabel), findsNothing);
    });

    testWidgets('TEMPORARY test start: list, search by id, opens from node',
        (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '201');
      await showTab(tester, nav, allowTestStartNode: true);

      await tester.tap(find.text(chooseEntranceLabel));
      await tester.pumpAndSettle();
      await tester.tap(find.text(testStartNodeLabel));
      await tester.pumpAndSettle();

      // Floor 1 and the destination's floor 2.
      for (final t in ['Corner (…X1)', 'Hall (…H1)', 'Hall 2 (…H2)']) {
        expect(find.text(t), findsOneWidget);
      }

      // Name first: "Stairs A", not the label "Stairs"; label search works.
      await tester.enterText(find.byType(TextField), 'stairs');
      await tester.pumpAndSettle();
      expect(find.text('Stairs A (…S1)'), findsOneWidget);
      expect(find.text('Stairs A (…S2)'), findsOneWidget);
      expect(find.text('Stairs (…S1)'), findsNothing);

      await tester.enterText(find.byType(TextField), 'r201');
      await tester.pumpAndSettle();
      expect(find.text('Room 201 (…R201)'), findsOneWidget);
      expect(find.text('Corner (…X1)'), findsNothing);

      await tester.enterText(find.byType(TextField), 'X1');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Corner (…X1)'));
      await tester.pumpAndSettle();

      expect(unityScreen(tester).startTestNodeId, 'X1');
      expect(unityScreen(tester).startEntranceNodeId, isNull);
      expect(unityScreen(tester).destinationId, '201');
      await close(tester);
    });

    testWidgets('no linked entrance: says so, opens nothing', (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '101');
      await showTab(tester, nav,
          loadIndoor: (_) async => qrBuilding(entranceActive: false));

      await tester.tap(find.text(chooseEntranceLabel));
      await tester.pumpAndSettle();

      expect(find.text(noEntranceLinkedMessage), findsOneWidget);
      expect(find.byType(UnityArScreen), findsNothing);
    });

    testWidgets('the indoor map fails to load: says so', (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '101');
      await showTab(tester, nav,
          loadIndoor: (_) async => throw Exception('offline'));

      await tester.tap(find.text(chooseEntranceLabel));
      await tester.pumpAndSettle();

      expect(find.text(IndoorNavigationRepository.connectionErrorMessage),
          findsOneWidget);
      expect(find.byType(UnityArScreen), findsNothing);
    });

    testWidgets('without Unity neither start opens anything', (tester) async {
      unityInstalled(false);
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '7');
      await showTab(tester, nav);

      for (final label in [scanEntranceQrLabel, chooseEntranceLabel]) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(find.text(indoorArNotInBuildMessage), findsWidgets);
        expect(find.byType(UnityArScreen), findsNothing);
      }
    });

    testWidgets('no outdoor AR or debug test route on the tab',
        (tester) async {
      final nav = cubit();
      addTearDown(nav.close);
      await routeTo(nav, 'room', '7');
      await showTab(tester, nav);

      expect(find.text('Start AR Navigation'), findsNothing);
      expect(find.text('Open AR Compass'), findsNothing);
      expect(find.text('AR test route'), findsNothing);
    });
  });

  testWidgets('the outdoor route panel has no AR button', (tester) async {
    final nav = cubit();
    addTearDown(nav.close);
    await routeTo(nav, 'room', '7');

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RouteInfoPanel(state: nav.state, onStart: () {}, onClear: () {}),
      ),
    ));

    expect(find.text('Start Navigation'), findsOneWidget);
    expect(find.text('AR Navigation'), findsNothing);
    expect(find.byIcon(Icons.view_in_ar), findsNothing);
  });
}

// ── The indoor AR destination search, without a database ──

class SearchBuildings implements BuildingRepository {
  @override
  Future<List<BuildingModel>> getBuildings({bool forceRefresh = false}) async =>
      const [hall];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class SearchRooms implements RoomRepository {
  @override
  Future<List<RoomModel>> searchRooms(String query) async =>
      'room 301'.contains(query.toLowerCase())
          ? const [RoomModel(id: 7, buildingId: buildingId, roomName: 'Room 301')]
          : const [];
  @override
  Future<Set<int>> inactiveRoomIds() async => const {};
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class SearchFacilities implements FacilityRepository {
  @override
  Future<List<Map<String, dynamic>>> getAllFacilityRows() async => const [
        {
          'id': 9,
          'building_id': buildingId,
          'roomname': 'Clinic',
          'buildings': {'id': buildingId, 'name': 'Annex Hall'},
        },
      ];
  @override
  Future<Set<int>> inactiveFacilityIds() async => const {};
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class SearchIndoor implements IndoorNavigationRepository {
  @override
  Future<List<IndoorNodeModel>> searchNodes(String query) async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
