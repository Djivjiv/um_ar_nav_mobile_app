import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:um_ar_mobile_app/core/network/connectivity_service.dart';
import 'package:um_ar_mobile_app/core/utils/navigation_preference.dart';
import 'package:um_ar_mobile_app/data/local/offline_cache.dart';
import 'package:um_ar_mobile_app/data/models/building_model.dart';
import 'package:um_ar_mobile_app/data/models/facility_model.dart';
import 'package:um_ar_mobile_app/data/models/floor_plan_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/indoor_node_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_node_model.dart';
import 'package:um_ar_mobile_app/data/models/room_model.dart';
import 'package:um_ar_mobile_app/data/repositories/building_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/facility_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/floor_plan_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/indoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/data/repositories/room_repository.dart';
import 'package:um_ar_mobile_app/domain/services/ar_info_overlay.dart';
import 'package:um_ar_mobile_app/presentation/bloc/auth/auth_cubit.dart';
import 'package:um_ar_mobile_app/presentation/bloc/building/building_cubit.dart';
import 'package:um_ar_mobile_app/presentation/bloc/navigation/indoor_nav_cubit.dart';
import 'package:um_ar_mobile_app/presentation/bloc/navigation/outdoor_nav_cubit.dart';
import 'package:um_ar_mobile_app/presentation/bloc/search/search_cubit.dart';
import 'package:um_ar_mobile_app/presentation/routes/app_router.dart';
import 'package:um_ar_mobile_app/presentation/screens/map/map_screen.dart';
import 'package:um_ar_mobile_app/presentation/screens/places/facility_detail_page.dart';
import 'package:um_ar_mobile_app/presentation/widgets/building_label_marker.dart';
import 'package:um_ar_mobile_app/presentation/widgets/location_not_set_note.dart';
import 'package:um_ar_mobile_app/presentation/widgets/route_start_picker.dart';

import 'support/feedback_fakes.dart';
import 'support/visitor_fakes.dart';

/// Annex Hall (3) is on the map; the Shed (4) has no position yet. The hall
/// is listed first, so "fall back to the first building" puts the Shed's
/// rooms at the hall.
const hall = BuildingModel(
  id: 3,
  name: 'Annex Hall',
  lat: 7.0670,
  lng: 125.5950,
  floorCount: 2,
  openingHours: '7am – 9pm',
);
const shed = BuildingModel(
  id: 4,
  name: 'Shed',
  floorCount: 1,
  openingHours: '8am – 5pm',
  contact: '0917 000 0000',
);
const campus = [hall, shed];

const shedRoom = <String, dynamic>{
  'type': 'room',
  'id': '41',
  'name': 'Storage 41',
  'subtitle': 'Shed — Floor 1',
  'building_id': 4,
  'floor': 1,
  'icon': Icons.door_front_door_outlined,
  'color': Colors.blue,
};
final hallRoom = <String, dynamic>{
  ...shedRoom,
  'id': '31',
  'name': 'Lab 31',
  'subtitle': 'Annex Hall — Floor 1',
  'building_id': 3,
};

final notSetReason = navigateNeedsLocationReason('Shed');

class FakeBuildings implements BuildingRepository {
  @override
  Future<List<BuildingModel>> getBuildings({bool forceRefresh = false}) async =>
      campus;
  @override
  Future<BuildingModel?> getBuildingById(int id) async =>
      placeBuilding(campus, id);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeRooms implements RoomRepository {
  @override
  Future<List<RoomModel>> getRoomsForBuilding(int buildingId) async => const [];
  @override
  Future<List<Map<String, dynamic>>> getAllRoomRows() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeFacilities implements FacilityRepository {
  @override
  Future<List<FacilityModel>> getFacilitiesForBuilding(int buildingId) async =>
      const [];
  @override
  Future<List<Map<String, dynamic>>> getAllFacilityRows() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeFloors implements FloorPlanRepository {
  @override
  Future<List<FloorPlanModel>> getFloorsForBuilding(int buildingId) async =>
      const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeIndoor implements IndoorNavigationRepository {
  @override
  Future<List<IndoorNodeModel>> getNodesForFloor(String floorPlanId) async =>
      const [];
  @override
  Future<List<IndoorEdgeModel>> getEdgesForFloor(String floorPlanId) async =>
      const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// `far` is the node nearest 0,0 — where a missing position used to land.
/// `h1` is the hall's entrance; the Shed has none unless [shedEntrance].
class FakeOutdoor implements OutdoorNavigationRepository {
  FakeOutdoor({this.shedEntrance = false});

  final bool shedEntrance;
  final nearestCalls = <LatLng>[];

  @override
  List<OutdoorNodeModel> get nodes => [
    const OutdoorNodeModel(id: 'far', lat: 7.0600, lng: 125.5800),
    const OutdoorNodeModel(
      id: 'h1',
      lat: 7.0669,
      lng: 125.5949,
      buildingId: 3,
      isEntrance: true,
    ),
    if (shedEntrance)
      const OutdoorNodeModel(
        id: 's1',
        lat: 7.0660,
        lng: 125.5940,
        buildingId: 4,
        isEntrance: true,
      ),
  ];
  @override
  List<OutdoorEdgeModel> get edges => const [
    OutdoorEdgeModel(id: 'e1', fromNode: 'far', toNode: 'h1', weight: 100),
  ];
  @override
  bool get isLoaded => true;
  @override
  Future<void> loadGraph({bool forceRefresh = false}) async {}

  @override
  OutdoorNodeModel? nearestNode(double lat, double lng) {
    nearestCalls.add(LatLng(lat, lng));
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void usePhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// The app's real routes, starting at [start].
Future<void> pumpApp(WidgetTester tester, {required String start}) async {
  usePhone(tester);
  final buildings = FakeBuildings();
  final rooms = FakeRooms();
  final facilities = FakeFacilities();
  final indoor = FakeIndoor();
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider<BuildingRepository>.value(value: buildings),
        RepositoryProvider<RoomRepository>.value(value: rooms),
        RepositoryProvider<FacilityRepository>.value(value: facilities),
        RepositoryProvider<FloorPlanRepository>.value(value: FakeFloors()),
        RepositoryProvider<IndoorNavigationRepository>.value(value: indoor),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<AuthCubit>.value(
            value: SeededAuthCubit(state: AuthAuthenticated(student(userA))),
          ),
          BlocProvider(
            create: (_) => BuildingCubit(buildings, rooms, facilities),
          ),
          BlocProvider(create: (_) => OutdoorNavCubit(FakeOutdoor())),
          BlocProvider(create: (_) => IndoorNavCubit(indoor)),
          BlocProvider(
            create: (_) => SearchCubit(buildings, rooms, indoor, facilities),
          ),
        ],
        child: Builder(
          builder: (context) {
            final router = AppRouter.build(context, initialLocation: start);
            return MaterialApp.router(routerConfig: router);
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> tearDownApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 1));
}

/// The enabled state of the button labelled [label].
bool enabled(WidgetTester tester, String label) {
  final button = tester.widget<ButtonStyleButton>(
    find.ancestor(
      of: find.text(label),
      matching: find.bySubtype<ButtonStyleButton>(),
    ),
  );
  return button.onPressed != null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BuildingModel keeps a missing position missing', () {
    BuildingModel row(Object? lat, Object? lng) =>
        BuildingModel.fromMap({'id': 9, 'name': 'B', 'lat': lat, 'lng': lng});

    test('null lat / lng stay null, not 0.0', () {
      final b = row(null, null);
      expect(b.lat, isNull);
      expect(b.lng, isNull);
      expect(b.hasLocation, isFalse);
      expect(b.location, isNull);
    });

    test('columns left out entirely: no position', () {
      final b = BuildingModel.fromMap({'id': 9, 'name': 'B'});
      expect(b.hasLocation, isFalse);
      expect(b.lat, isNull);
    });

    test('only one coordinate is no position at all', () {
      for (final b in [row(7.06, null), row(null, 125.59)]) {
        expect(b.hasLocation, isFalse);
        expect(b.lat, isNull);
        expect(b.lng, isNull);
      }
    });

    test('the 0,0 placeholder and impossible values are no position', () {
      for (final b in [
        row(0, 0),
        row(0.0, 0.0),
        row(91, 125.59),
        row(7.06, 181),
        row('x', 'y'),
      ]) {
        expect(b.hasLocation, isFalse, reason: '${b.lat},${b.lng}');
      }
    });

    test('a real position is kept exactly (numbers or text)', () {
      for (final b in [row(7.0671, 125.5951), row('7.0671', '125.5951')]) {
        expect(b.hasLocation, isTrue);
        expect(b.location, const LatLng(7.0671, 125.5951));
      }
      // A real point on one axis' zero line is still a position.
      expect(row(0, 125.59).hasLocation, isTrue);
    });
  });

  group('the repository keeps buildings without a position', () {
    late OfflineCache cache;
    // Nothing listens: every request fails and the saved copy is used.
    late SupabaseClient unreachable;

    setUp(() async {
      unreachable = SupabaseClient('http://127.0.0.1:9', 'test-key');
      SharedPreferences.setMockInitialValues({});
      cache = OfflineCache(
        connectivity: ConnectivityService(probe: () async => false),
        networkTimeout: const Duration(seconds: 3),
      );
      await cache.save(BuildingRepository.cacheKey, [
        {'id': 3, 'name': 'Annex Hall', 'lat': 7.067, 'lng': 125.595},
        {'id': 4, 'name': 'Shed', 'lat': null, 'lng': null},
        {'id': 5, 'name': 'Old row', 'lat': 0, 'lng': 0},
      ]);
    });

    test('getBuildings lists them, with no position', () async {
      final list = await BuildingRepository(unreachable, cache).getBuildings();
      expect(list.map((b) => b.id), [3, 4, 5]);
      expect(list.map((b) => b.hasLocation), [true, false, false]);
      expect(list[1].lat, isNull);
    });

    test('getBuildingById finds one the same way', () async {
      final repo = BuildingRepository(unreachable, cache);
      final shed = await repo.getBuildingById(4);
      expect(shed?.name, 'Shed');
      expect(shed?.hasLocation, isFalse);
      expect(shed?.lat, isNull);
      // Also when the list was loaded first (the cached path).
      await repo.getBuildings();
      expect((await repo.getBuildingById(5))?.hasLocation, isFalse);
    });
  });

  group('no start node from a missing position', () {
    test(
      'no entrances and no position: no start, no nearest-node guess',
      () async {
        final repo = FakeOutdoor();
        final nav = OutdoorNavCubit(repo);
        await nav.ensureGraph();
        expect(nav.startNodeForBuilding(shed), isNull);
        expect(nav.startNodeForBuilding(shed, towards: hall.location), isNull);
        expect(repo.nearestCalls, isEmpty);
      },
    );

    test('a building with an entrance still starts there', () async {
      final repo = FakeOutdoor(shedEntrance: true);
      final nav = OutdoorNavCubit(repo);
      await nav.ensureGraph();
      expect(nav.startNodeForBuilding(shed, towards: hall.location), 's1');
      expect(repo.nearestCalls, isEmpty);
    });

    test('a destination without a position: an entrance, never 0,0', () async {
      final repo = FakeOutdoor();
      final nav = OutdoorNavCubit(repo);
      await nav.ensureGraph();
      expect(nav.startNodeForBuilding(hall, towards: shed.location), 'h1');
      expect(repo.nearestCalls, isEmpty);
    });

    test(
      'a placed building with no entrance still uses its own position',
      () async {
        final repo = FakeOutdoor();
        final nav = OutdoorNavCubit(repo);
        await nav.ensureGraph();
        const yard = BuildingModel(
          id: 8,
          name: 'Yard',
          lat: 7.0601,
          lng: 125.5801,
        );
        expect(nav.startNodeForBuilding(yard), 'far');
        expect(repo.nearestCalls, [yard.location]);
      },
    );

    testWidgets('the start picker only offers buildings a trip can leave', (
      tester,
    ) async {
      final nav = OutdoorNavCubit(FakeOutdoor());
      const annexDestination = BuildingModel(
        id: 7,
        name: 'Gym',
        lat: 7.0650,
        lng: 125.5900,
      );
      await tester.pumpWidget(
        RepositoryProvider<BuildingRepository>.value(
          value: FakeBuildings(),
          child: BlocProvider.value(
            value: nav,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => ElevatedButton(
                    onPressed: () => startRouteToBuilding(
                      ctx,
                      annexDestination,
                      locate: () async => null,
                    ),
                    child: const Text('go'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(find.text('Where are you starting from?'), findsOneWidget);
      expect(find.text('Annex Hall'), findsOneWidget);
      expect(find.text('Shed'), findsNothing);
    });
  });

  group('the AR card never uses a missing position', () {
    const here = LatLng(7.0670, 125.5950);

    test('a building without a position is never the one "near" you', () {
      final b = arInfoBuilding(buildings: const [shed], position: here);
      expect(b, isNull);
    });

    test('it can still be the destination, by the route distance', () {
      final b = arInfoBuilding(
        buildings: const [shed],
        position: here,
        destinationId: shed.id,
        metersToDestination: 5,
      );
      expect(b?.id, shed.id);
    });
  });

  group('map pins', () {
    test('only buildings with a position get a label marker', () {
      expect(BuildingLabelMarker.build(hall, () {}).point, hall.location);
    });

    testWidgets('the campus map leaves out a building without a position', (
      tester,
    ) async {
      await pumpApp(tester, start: '/map');
      final map = tester.element(find.byType(MapScreen));
      map.read<BuildingCubit>().loadBuildings();
      await tester.pumpAndSettle();
      // Zoom in so labels show.
      final controller = tester
          .widget<FlutterMap>(find.byType(FlutterMap))
          .mapController!;
      controller.move(hall.location!, 19);
      await tester.pumpAndSettle();

      final onMap = find.descendant(
        of: find.byType(FlutterMap),
        matching: find.byType(Text),
      );
      final labels = tester.widgetList<Text>(onMap).map((t) => t.data);
      expect(labels, contains('Annex Hall'));
      expect(labels, isNot(contains('Shed')));

      await tearDownApp(tester);
    });
  });

  group('a room in a building without a position (map search)', () {
    test('it has no location and is never put at the first building', () {
      expect(placeBuilding(campus, 4), shed);
      expect(placeBuilding(campus, 99), isNull);
      expect(placeLocation(shedRoom, shed), isNull);
      expect(placeLocation(shedRoom, placeBuilding(campus, 99)), isNull);
      expect(placeLocation(hallRoom, hall), hall.location);
      // A building's own lat / lng still count, and a null one does not.
      expect(
        placeLocation({'type': 'building', 'lat': null, 'lng': null}, shed),
        isNull,
      );
      // One coordinate alone is no position either.
      expect(
        placeLocation({'type': 'building', 'lat': 7.06, 'lng': null}, null),
        isNull,
      );
    });

    test('the route planner uses that rule, with no unchecked casts', () {
      final map = File(
        'lib/presentation/screens/map/map_screen.dart',
      ).readAsStringSync();
      final latLngFor = map
          .split('LatLng? _latLngFor(')[1]
          .split('int? _buildingIdFor(')[0];
      expect(latLngFor, contains('placeLocation('));
      expect(latLngFor, isNot(contains('as num')));
      expect(map, isNot(contains('_buildings.first')));
    });

    test('the route planner names the building that has no position', () {
      expect(unplacedEndpointMessage(shed), notSetReason);
      expect(
        unplacedEndpointMessage(null),
        'Could not resolve those locations on the map.',
      );
    });

    const compass = EventChannel('hemanthraj/flutter_compass');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    setUp(() {
      NavigationPreference.getAndClear();
      messenger.setMockStreamHandler(
        compass,
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
    });
    tearDown(() => messenger.setMockStreamHandler(compass, null));

    Future<void> pick(WidgetTester tester, Map<String, dynamic> place) async {
      await pumpApp(tester, start: '/map');
      final map = tester.element(find.byType(MapScreen));
      map.read<BuildingCubit>().loadBuildings();
      await tester.pumpAndSettle();
      map.read<SearchCubit>().pickPlace(place);
      await tester.pumpAndSettle();
      await tester.drag(
        find.byType(DraggableScrollableSheet).last,
        const Offset(0, -500),
      );
      await tester.pumpAndSettle();
    }

    Finder pin() => find.descendant(
      of: find.byType(FlutterMap),
      matching: find.byIcon(Icons.door_front_door_outlined),
    );

    testWidgets('shows the room, no pin, the note and Navigate off', (
      tester,
    ) async {
      await pick(tester, shedRoom);

      expect(find.text('Storage 41'), findsWidgets);
      expect(pin(), findsNothing);
      expect(find.text(locationNotSetMessage), findsOneWidget);
      expect(find.text(notSetReason), findsOneWidget);
      expect(enabled(tester, 'Navigate Here'), isFalse);

      await tearDownApp(tester);
    });

    testWidgets('a room whose building is not loaded: never the first one', (
      tester,
    ) async {
      // Building 99 isn't in the list, as a filtered-out one used to be.
      await pick(tester, {
        ...shedRoom,
        'subtitle': 'Old Wing — Floor 1',
        'building_id': 99,
      });

      expect(pin(), findsNothing);
      expect(find.text(locationNotSetMessage), findsOneWidget);
      expect(
        find.text(navigateNeedsLocationReason('Old Wing')),
        findsOneWidget,
      );
      expect(enabled(tester, 'Navigate Here'), isFalse);

      await tearDownApp(tester);
    });

    testWidgets(
      "a building that isn't loaded shows none of another's details",
      (tester) async {
        await pick(tester, {
          'type': 'building',
          'id': '99',
          'name': 'Old Wing',
          'subtitle': 'Building',
          'lat': null,
          'lng': null,
          'icon': Icons.business,
          'color': Colors.red,
        });

        expect(find.text('7am – 9pm'), findsNothing); // the hall's hours
        expect(find.text('2 floors'), findsNothing); // the hall's floors
        expect(find.text(locationNotSetMessage), findsOneWidget);
        expect(enabled(tester, 'Navigate Here'), isFalse);

        await tearDownApp(tester);
      },
    );

    testWidgets('a room in a placed building: pin and Navigate as before', (
      tester,
    ) async {
      await pick(tester, hallRoom);

      expect(pin(), findsOneWidget);
      expect(find.text(locationNotSetMessage), findsNothing);
      expect(enabled(tester, 'Navigate Here'), isTrue);

      await tearDownApp(tester);
    });
  });

  group('detail screens open, show information and turn Navigate off', () {
    testWidgets('building detail', (tester) async {
      await pumpApp(tester, start: '/building/4');

      expect(find.text('Shed'), findsWidgets);
      expect(find.text('8am – 5pm'), findsOneWidget);
      expect(find.text('0917 000 0000'), findsOneWidget);
      expect(find.text(locationNotSetMessage), findsOneWidget);
      expect(find.text(notSetReason), findsOneWidget);
      expect(enabled(tester, 'Navigate Here'), isFalse);

      await tearDownApp(tester);
    });

    testWidgets('building detail with a position is unchanged', (tester) async {
      await pumpApp(tester, start: '/building/3');

      expect(find.text(locationNotSetMessage), findsNothing);
      expect(enabled(tester, 'Navigate Here'), isTrue);

      await tearDownApp(tester);
    });

    testWidgets('the Places list', (tester) async {
      await pumpApp(tester, start: '/places');

      final shedCard = find
          .ancestor(of: find.text('Shed'), matching: find.byType(Column))
          .first;
      expect(
        find.descendant(
          of: shedCard,
          matching: find.text(locationNotSetMessage),
        ),
        findsOneWidget,
      );
      final buttons = tester
          .widgetList<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Navigate'),
          )
          .toList();
      expect(buttons.map((b) => b.onPressed != null), [true, false]);

      await tearDownApp(tester);
    });

    testWidgets('a facility in that building', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        const MaterialApp(
          home: FacilityDetailPage(
            facility: FacilityModel(
              id: 1,
              buildingId: 4,
              roomName: 'Tool desk',
            ),
            buildingName: 'Shed',
            building: shed,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Tool desk'), findsWidgets);
      expect(find.text(locationNotSetMessage), findsOneWidget);
      expect(enabled(tester, 'Navigate Here'), isFalse);
    });
  });
}
