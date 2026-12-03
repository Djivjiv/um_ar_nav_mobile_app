import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_edge_model.dart';
import 'package:um_ar_mobile_app/data/models/outdoor_node_model.dart';
import 'package:um_ar_mobile_app/data/repositories/outdoor_navigation_repository.dart';
import 'package:um_ar_mobile_app/presentation/bloc/navigation/outdoor_nav_cubit.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/ar_screen.dart';
import 'package:um_ar_mobile_app/presentation/screens/ar/unity_ar_screen.dart';
import 'package:um_ar_mobile_app/services/ar_permissions.dart';
import 'package:um_ar_mobile_app/services/unity_bridge_service.dart';

/// Permissions whose answers the test sets; counts every request.
class FakePermissions extends ArPermissions {
  FakePermissions({
    this.cameraNow = ArPermission.denied,
    this.locationNow = ArPermission.denied,
    List<ArPermission>? cameraAnswers,
    List<ArPermission>? locationAnswers,
  })  : cameraAnswers = cameraAnswers ?? [ArPermission.granted],
        locationAnswers = locationAnswers ?? [ArPermission.granted];

  ArPermission cameraNow;
  ArPermission locationNow;

  /// What each request answers, in turn (the last one repeats).
  final List<ArPermission> cameraAnswers;
  final List<ArPermission> locationAnswers;
  int cameraRequests = 0;
  int locationRequests = 0;
  int settingsOpened = 0;

  ArPermission _next(List<ArPermission> answers, int i) =>
      answers[i.clamp(0, answers.length - 1)];

  @override
  Future<ArPermission> camera() async => cameraNow;
  @override
  Future<ArPermission> location() async => locationNow;
  @override
  Future<ArPermission> requestCamera() async =>
      cameraNow = _next(cameraAnswers, cameraRequests++);
  @override
  Future<ArPermission> requestLocation() async =>
      locationNow = _next(locationAnswers, locationRequests++);
  @override
  Future<void> openSettings() async => settingsOpened++;
}

/// A screen with one button that runs [ensureArPermissions].
class Gate extends StatelessWidget {
  const Gate(this.permissions, this.results, {super.key});
  final ArPermissions permissions;
  final List<bool> results;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => results.add(
                await ensureArPermissions(context, permissions: permissions)),
            child: const Text('Open AR'),
          ),
        ),
      );
}

void main() {
  late List<bool> results;
  setUp(() => results = []);

  Future<void> open(WidgetTester tester, FakePermissions p) async {
    await tester.pumpWidget(MaterialApp(home: Gate(p, results)));
    await tester.tap(find.text('Open AR'));
    await tester.pumpAndSettle();
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  group('ensureArPermissions', () {
    testWidgets('both already allowed: no dialog, nothing asked',
        (tester) async {
      final p = FakePermissions(
          cameraNow: ArPermission.granted, locationNow: ArPermission.granted);
      await open(tester, p);
      expect(find.byType(AlertDialog), findsNothing);
      expect(results, [true]);
      expect(p.cameraRequests + p.locationRequests, 0);
    });

    testWidgets('explains first, then asks only for what is missing',
        (tester) async {
      final p = FakePermissions(locationNow: ArPermission.granted);
      await open(tester, p);
      expect(find.text(ArPermissionText.explainTitle), findsOneWidget);
      expect(find.text(ArPermissionText.explainBody), findsOneWidget);
      expect(p.cameraRequests, 0, reason: 'nothing asked before Continue');

      await tapText(tester, ArPermissionText.continueLabel);
      expect(results, [true]);
      expect(p.cameraRequests, 1);
      expect(p.locationRequests, 0);
    });

    testWidgets('"Not now" asks nothing and does not open AR',
        (tester) async {
      final p = FakePermissions();
      await open(tester, p);
      await tapText(tester, ArPermissionText.notNow);
      expect(results, [false]);
      expect(p.cameraRequests + p.locationRequests, 0);
    });

    testWidgets('denied: says what is missing, Try again can still succeed',
        (tester) async {
      final p = FakePermissions(
          locationNow: ArPermission.granted,
          cameraAnswers: [ArPermission.denied, ArPermission.granted]);
      await open(tester, p);
      await tapText(tester, ArPermissionText.continueLabel);

      expect(find.text(ArPermissionText.deniedTitle), findsOneWidget);
      expect(find.textContaining('needs camera access'), findsOneWidget);
      expect(find.text(ArPermissionText.openSettings), findsNothing);
      expect(results, isEmpty, reason: 'still deciding');

      await tapText(tester, ArPermissionText.tryAgain);
      expect(results, [true]);
      expect(p.cameraRequests, 2);
    });

    testWidgets('denied and cancelled: AR does not open', (tester) async {
      final p = FakePermissions(cameraAnswers: [ArPermission.denied]);
      await open(tester, p);
      await tapText(tester, ArPermissionText.continueLabel);
      await tapText(tester, ArPermissionText.cancel);
      expect(results, [false]);
    });

    testWidgets('camera refused for good: a Settings button, AR stays shut',
        (tester) async {
      final p = FakePermissions(
          locationNow: ArPermission.granted,
          cameraAnswers: [ArPermission.permanentlyDenied]);
      await open(tester, p);
      await tapText(tester, ArPermissionText.continueLabel);

      expect(find.textContaining('turn it on in Settings'), findsOneWidget);
      expect(find.text(ArPermissionText.tryAgain), findsNothing);
      await tapText(tester, ArPermissionText.openSettings);
      expect(p.settingsOpened, 1);
      expect(results, [false]);
    });

    testWidgets('location refused for good: Settings too, both named',
        (tester) async {
      final p = FakePermissions(
          locationNow: ArPermission.permanentlyDenied,
          cameraAnswers: [ArPermission.denied],
          locationAnswers: [ArPermission.permanentlyDenied]);
      await open(tester, p);
      await tapText(tester, ArPermissionText.continueLabel);
      expect(find.textContaining('needs camera and location access'),
          findsOneWidget);
      expect(find.text(ArPermissionText.openSettings), findsOneWidget);
      await tapText(tester, ArPermissionText.openSettings);
      expect(results, [false]);
    });
  });

  group('the Unity bridge camera calls', () {
    const channel = MethodChannel('com.um.arnav/unity');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('pass the native answer through', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'cameraPermission'
            ? 'denied'
            : 'permanentlyDenied';
      });
      const p = ArPermissions();
      expect(await p.camera(), ArPermission.denied);
      expect(await p.requestCamera(), ArPermission.permanentlyDenied);
      expect(calls, ['cameraPermission', 'requestCameraPermission']);
    });

    test('no native side or an error means not allowed', () async {
      expect(await UnityBridgeService.instance.cameraPermission(), 'denied');
      messenger.setMockMethodCallHandler(
          channel, (_) async => throw PlatformException(code: 'x'));
      expect(await UnityBridgeService.instance.requestCameraPermission(),
          'denied');
    });
  });

  group('the AR tab', () {
    const channel = MethodChannel('com.um.arnav/unity');
    const events = EventChannel('com.um.arnav/unity_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final realPermissions = ArPermissions.instance;

    setUp(() {
      // Unity is installed, and starts.
      messenger.setMockMethodCallHandler(channel, (_) async => true);
      messenger.setMockStreamHandler(
          events, MockStreamHandler.inline(onListen: (_, _) {}));
    });
    tearDown(() {
      ArPermissions.instance = realPermissions;
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockStreamHandler(events, null);
    });

    Future<void> startAr(WidgetTester tester) async {
      final nav = OutdoorNavCubit(TwoNodes());
      // Indoor AR needs a room or facility destination.
      await nav.findRouteBetween(
          fromNodeId: 'a',
          toNodeId: 'b',
          fromName: 'Gate',
          toName: 'Room 301',
          toType: 'room',
          toId: '7',
          toBuildingId: 5);
      addTearDown(nav.close);
      await tester.pumpWidget(BlocProvider.value(
          value: nav, child: const MaterialApp(home: ArScreen())));
      await tester.tap(find.text(scanEntranceQrLabel));
      await tester.pumpAndSettle();
    }

    testWidgets('does not open Unity without camera permission',
        (tester) async {
      ArPermissions.instance = FakePermissions(
          locationNow: ArPermission.granted,
          cameraAnswers: [ArPermission.permanentlyDenied]);
      await startAr(tester);
      await tapText(tester, ArPermissionText.continueLabel);
      await tapText(tester, ArPermissionText.openSettings);
      expect(find.byType(UnityArScreen), findsNothing);
    });

    testWidgets('opens Unity once both are allowed', (tester) async {
      ArPermissions.instance = FakePermissions(
          cameraNow: ArPermission.granted, locationNow: ArPermission.granted);
      await startAr(tester);
      expect(find.byType(UnityArScreen), findsOneWidget);
    });
  });
}

class TwoNodes implements OutdoorNavigationRepository {
  @override
  final List<OutdoorNodeModel> nodes = const [
    OutdoorNodeModel(id: 'a', lat: 7.0640, lng: 125.594),
    OutdoorNodeModel(id: 'b', lat: 7.0655, lng: 125.594),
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
