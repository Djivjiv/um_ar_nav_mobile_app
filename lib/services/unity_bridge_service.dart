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
/// Messages to the running player ([sendRoute], [sendIndoorRoute], [clear],
/// [realign]) go through `UnitySendMessage`; Unity's replies (`ready`,
/// `status`, `arrived`, `qr_scanned`) arrive on [events]. See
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
  /// `{'event': 'ready' | 'status' | 'arrived' | 'qr_scanned' | 'error',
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

  /// Opens the Unity player for outdoor guidance. `routeData` (from
  /// `ARRouteMessage.toJson()`) also rides along in the launch intent; the
  /// route itself is sent with [sendRoute] once Unity reports `ready`.
  Future<bool> startOutdoorNavigation(Map<String, dynamic> routeData) =>
      _invoke('startOutdoorNavigation', routeData);

  /// Opens the Unity player for indoor guidance; see
  /// [startOutdoorNavigation]. `indoorData` is `ARIndoorRouteMessage.toJson()`.
  Future<bool> startIndoorNavigation(Map<String, dynamic> indoorData) =>
      _invoke('startIndoorNavigation', indoorData);

  /// Sends `clear` to Unity, then closes the Unity player if it is open.
  Future<bool> stopNavigation() => _invoke('stopNavigation', null);

  /// Sends [message] to the running player. False when Unity isn't there.
  Future<bool> send(AROutgoingMessage message) =>
      _invoke('sendToUnity', message.toJsonString());

  Future<bool> sendRoute(ARRouteMessage route) => send(route);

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
