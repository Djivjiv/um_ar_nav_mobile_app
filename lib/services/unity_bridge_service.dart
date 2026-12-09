import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/models/ar_messages.dart';

/// Bridges Flutter to a Unity AR player embedded as its own Android
/// Activity — exported from Unity as an Android Library (.aar), NOT via
/// `flutter_unity_widget` (see `unity-ar-blocked` project memory for why
/// that package doesn't work on this project's Android toolchain).
///
/// Talks to native code purely through a [MethodChannel] (Flutter → Unity)
/// and an [EventChannel] (Unity → Flutter). The native side lives at
/// `android/app/src/main/kotlin/.../UnityBridge.kt`.
///
/// Messages to the running player ([sendIndoorRoute], [clear], [realign]) go through `UnitySendMessage`; Unity's replies (`ready`,
/// `status`, `arrived`, `qr_scanned`, `exit`) arrive on [events]. See
/// `ar_messages.dart` for the JSON.
///
/// Without a Unity player (android/unityLibrary is still empty)
/// [isAvailable] is `false` and every call resolves to `false` — gracefully,
/// not by crashing.
class UnityBridgeService {
  UnityBridgeService._();
  static final UnityBridgeService instance = UnityBridgeService._();

  static const MethodChannel _methodChannel =
      MethodChannel('com.um.arnav/unity');
  static const EventChannel _eventChannel =
      EventChannel('com.um.arnav/unity_events');

  Stream<Map<String, dynamic>>? _events;

  /// Broadcast stream of events the native/Unity side sends back, each a
  /// `{'event': 'ready' | 'status' | 'arrived' | 'qr_scanned' | 'exit' |
  /// 'error',
  /// ...payload}` map (see [parseARIncoming]).
  Stream<Map<String, dynamic>> get events =>
      _events ??= _eventChannel.receiveBroadcastStream().map(_asEventMap);

  Map<String, dynamic> _asEventMap(dynamic raw) {
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return <String, dynamic>{
      'event': 'error',
      'message': 'Malformed Unity event: $raw',
    };
  }

  /// Whether a real Unity player is available on the native side right now.
  /// A cheap local check (class-presence reflection) — no Unity boot, no
  /// activity launch — so it's safe to call before deciding whether to show
  /// Unity AR or go straight to the 2D/camera fallback.
  Future<bool> isAvailable() async {
    try {
      return await _methodChannel.invokeMethod<bool>('isUnityAvailable') ??
          false;
    } on PlatformException catch (e) {
      debugPrint('🎮 [UnityBridge] isAvailable failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens the Unity player for indoor guidance. [indoorData] rides along in
  /// the launch intent (`routeData`), which Unity does not read; the
  /// `indoor_route` itself is sent with [sendIndoorRoute] after the entrance
  /// QR code is checked, and again on every `ready`.
  ///
  /// There is no outdoor start: GPS-based outdoor AR was removed, so nothing
  /// calls the native `startOutdoorNavigation` any more.
  Future<bool> startIndoorNavigation(Map<String, dynamic> indoorData) =>
      _invoke('startIndoorNavigation', indoorData);

  /// Sends `clear` to Unity, then hides the player (see [hide]). The player
  /// is never closed.
  Future<bool> stopNavigation() => _invoke('stopNavigation', null);

  /// Brings the Flutter app back to the front. The Unity player is hidden,
  /// not destroyed: it keeps its state, and [startIndoorNavigation] shows it
  /// again. Unity is singleTask, so it comes back through onNewIntent and
  /// sends no new `ready`: send the route straight after reopening.
  Future<bool> hide() => _invoke('hideUnity', null);

  /// Whether the Unity player already exists (shown, or hidden behind the
  /// app). Then [startIndoorNavigation] reopens it and no `ready` follows.
  Future<bool> isRunning() async {
    try {
      return await _methodChannel.invokeMethod<bool>('isUnityRunning') ??
          false;
    } on PlatformException catch (e) {
      debugPrint('🎮 [UnityBridge] isRunning failed: ${e.message}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Sends [message] to the running player. False when Unity isn't there.
  Future<bool> send(AROutgoingMessage message) =>
      _invoke('sendToUnity', message.toJsonString());

  Future<bool> sendIndoorRoute(ARIndoorRouteMessage route) => send(route);

  /// Removes the route from the AR scene; the player stays open.
  Future<bool> clear() => send(const ARClearMessage());

  Future<bool> realign() => send(const ARRealignMessage());

  /// The camera permission, without asking. Never `permanentlyDenied`:
  /// Android only tells that after a request.
  Future<String> cameraPermission() => _permission('cameraPermission');

  /// Shows the system camera dialog when needed: `granted`, `denied` or
  /// `permanentlyDenied` (refused for good: only Settings can change it).
  Future<String> requestCameraPermission() =>
      _permission('requestCameraPermission');

  Future<String> _permission(String method) async {
    try {
      return await _methodChannel.invokeMethod<String>(method) ?? 'denied';
    } on PlatformException catch (e) {
      debugPrint('🎮 [UnityBridge] $method failed: ${e.message}');
      return 'denied';
    } on MissingPluginException {
      return 'denied';
    }
  }

  Future<bool> _invoke(String method, Object? args) async {
    try {
      final result = await _methodChannel.invokeMethod<bool>(method, args);
      return result ?? true;
    } on PlatformException catch (e) {
      debugPrint('🎮 [UnityBridge] $method failed: ${e.message}');
      return false;
    } on MissingPluginException {
      debugPrint('🎮 [UnityBridge] $method: no native Unity bridge registered');
      return false;
    }
  }
}
