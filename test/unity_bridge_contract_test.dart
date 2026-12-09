import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:um_ar_mobile_app/domain/models/ar_messages.dart';
import 'package:um_ar_mobile_app/services/unity_bridge_service.dart';

/// The Android side can't run here (no device, no Unity export), so the
/// Kotlin bridge is checked as source: what Unity and the build rely on.
const kotlinPath =
    'android/app/src/main/kotlin/com/example/um_ar_mobile_app/UnityBridge.kt';

String _kotlin() => File(kotlinPath).readAsStringSync();

/// [source] without `//` and `/* */` comments, so a rule is checked
/// against code only.
String _code(String source) => source
    .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
    .replaceAll(RegExp(r'//[^\n]*'), '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UnityBridge.kt', () {
    test('onUnityMessage(String) is a real Java static', () {
      expect(
        _code(_kotlin()),
        matches(RegExp(r'@JvmStatic\s+fun onUnityMessage\(json: String\)')),
      );
      expect(_kotlin(), contains('object UnityBridge'));
    });

    test('it forwards Unity messages to the event channel on the main thread',
        () {
      final code = _code(_kotlin());
      final body = code.substring(code.indexOf('fun onUnityMessage'));
      expect(body, contains('mainHandler.post { emitEvent(payload) }'));
      expect(body, contains('"event" to map["type"]'));
    });

    test('Unity is reached only by reflection: no compile-time dependency',
        () {
      final code = _code(_kotlin());
      expect(code, isNot(contains('import com.unity3d')));
      expect(code, isNot(matches(RegExp(r'[^"]com\.unity3d\.player\.\w+[^"]'))));
      expect(code, contains('"com.unity3d.player.UnityPlayer"'));
      expect(code, contains('getMethod('));
      expect(code, contains('"UnitySendMessage"'));
    });

    test('messages go to FlutterBridge.OnFlutterMessage', () {
      final code = _code(_kotlin());
      expect(code, contains('UNITY_GAME_OBJECT = "FlutterBridge"'));
      expect(code, contains('UNITY_METHOD = "OnFlutterMessage"'));
      expect(code,
          contains('method.invoke(null, UNITY_GAME_OBJECT, UNITY_METHOD, json)'));
    });

    test('a missing Unity class answers "Unity not available"', () {
      final code = _code(_kotlin());
      expect(code, contains('UNITY_NOT_AVAILABLE = "Unity not available"'));
      final send = code.substring(code.indexOf('fun sendToUnity'),
          code.indexOf('private fun stopUnity'));
      expect(send, contains('catch (e: Throwable)'));
      expect(send, contains('return UNITY_NOT_AVAILABLE'));
      expect(code, contains('result.error("UNITY_NOT_AVAILABLE", error, null)'));
    });

    test('stopNavigation sends clear, then hides Unity', () {
      final code = _code(_kotlin());
      expect(code, contains('CLEAR_MESSAGE = """{"type":"clear"}"""'));
      final stop = code.substring(code.indexOf('private fun stopUnity'),
          code.indexOf('private fun isUnityRunning'));
      final clear = stop.indexOf('sendToUnity(CLEAR_MESSAGE)');
      final hide = stop.indexOf('hideUnity()');
      expect(clear, greaterThanOrEqualTo(0));
      expect(hide, greaterThan(clear));
    });

    test('Unity is never finished or quit from the bridge', () {
      final code = _code(_kotlin());
      expect(code, isNot(contains('.finish()')));
      expect(code, isNot(contains('finishAffinity')));
    });

    test('hideUnity moves the recorded Flutter task to the front', () {
      final code = _code(_kotlin());
      final attach = code.substring(
          code.indexOf('fun attach('), code.indexOf('override fun onMethodCall'));
      expect(attach, contains('flutterTaskId = activity.taskId'));
      final hide = code.substring(code.indexOf('fun hideUnity()'),
          code.indexOf('@JvmStatic'));
      expect(hide, contains('appTasks'));
      expect(hide, contains('.moveToFront()'));
      expect(hide, contains('Log.d(TAG, "hideUnity'));
      // Never by starting MainActivity (taskAffinity="") from Unity's task.
      expect(hide, isNot(contains('startActivity')));
      expect(code, contains('"hideUnity" ->'));
      expect(code, contains('"isUnityRunning" ->'));
    });

    test("Unity's exit hides Unity natively and is forwarded as exit", () {
      final code = _code(_kotlin());
      expect(code, contains('EXIT_EVENT = "exit"'));
      final body = code.substring(code.indexOf('fun onUnityMessage'));
      expect(body,
          contains('if (payload["event"] == EXIT_EVENT) mainHandler.post { hideUnity() }'));
      expect(body, contains('mainHandler.post { emitEvent(payload) }'));
    });

    test('release shrinking keeps onUnityMessage', () {
      final rules = File('android/app/proguard-rules.pro').readAsStringSync();
      expect(rules, contains('com.example.um_ar_mobile_app.UnityBridge'));
      expect(rules, contains('public static void onUnityMessage(java.lang.String);'));
    });

    test('the TODOs this work closes are gone', () {
      expect(_kotlin(), isNot(contains('TODO(unity)')));
      final screen = File('lib/presentation/screens/ar/unity_ar_screen.dart')
          .readAsStringSync();
      expect(screen, isNot(contains('TODO(unity)')));
    });
  });

  group('UnityBridgeService over the method channel', () {
    const channel = MethodChannel('com.um.arnav/unity');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    /// Answers like UnityBridge.kt: [unity] false = the class is missing.
    void native({required bool unity}) {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'sendToUnity' && !unity) {
          throw PlatformException(
              code: 'UNITY_NOT_AVAILABLE', message: 'Unity not available');
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }

    Map<String, dynamic> sentJson(int i) =>
        jsonDecode(calls[i].arguments as String) as Map<String, dynamic>;

    test('startIndoorNavigation opens Unity through the native call',
        () async {
      native(unity: true);

      expect(
          await UnityBridgeService.instance
              .startIndoorNavigation(const <String, dynamic>{}),
          isTrue);

      expect(calls.single.method, 'startIndoorNavigation');
    });

    test('the app has no outdoor AR sender left', () {
      final sources = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .map((f) => (f.path, f.readAsStringSync()));
      for (final (path, text) in sources) {
        for (final banned in [
          'startOutdoorNavigation(',
          'sendRoute(',
          'ARRouteMessage',
          'ARRouteNode',
          "'route'",
          'OutdoorArRepository',
          'planArRoute',
        ]) {
          expect(text, isNot(contains(banned)), reason: '$banned in $path');
        }
      }
    });

    test('sendIndoorRoute, clear and realign', () async {
      native(unity: true);
      const indoor = ARIndoorRouteMessage(
        building: '5',
        floor: 1,
        metersPerPixel: 0.05,
        floorScaleCalibrated: false,
        destinationName: 'Room 101',
        arriveRadiusMeters: 3.0,
        nodes: [ARIndoorNode(id: 'E1', x: 1, y: 2, xm: 0.05, ym: 0.1, floor: 1)],
      );
      final bridge = UnityBridgeService.instance;

      await bridge.sendIndoorRoute(indoor);
      await bridge.clear();
      await bridge.realign();

      expect([for (final c in calls) c.method],
          ['sendToUnity', 'sendToUnity', 'sendToUnity']);
      expect(sentJson(0)['type'], 'indoor_route');
      expect(sentJson(1), {'type': 'clear'});
      expect(sentJson(2), {'type': 'realign'});
    });

    test('without Unity, a send is false — never a crash', () async {
      native(unity: false);
      expect(await UnityBridgeService.instance.realign(), isFalse);
    });

    test('with no native bridge at all, a send is false', () async {
      expect(await UnityBridgeService.instance.clear(), isFalse);
    });

    test('stopNavigation is one native call (clear + hide are native)',
        () async {
      native(unity: true);
      expect(await UnityBridgeService.instance.stopNavigation(), isTrue);
      expect(calls.single.method, 'stopNavigation');
    });

    test('hide and isRunning are native calls', () async {
      native(unity: true);
      expect(await UnityBridgeService.instance.hide(), isTrue);
      expect(await UnityBridgeService.instance.isRunning(), isTrue);
      expect([for (final c in calls) c.method], ['hideUnity', 'isUnityRunning']);
    });

    test('with no native bridge, isRunning is false', () async {
      expect(await UnityBridgeService.instance.isRunning(), isFalse);
    });
  });
}
