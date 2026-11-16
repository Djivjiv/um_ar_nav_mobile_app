import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../core/constants/app_colors.dart';
import 'unity_bridge_service.dart';

enum ArPermission { granted, denied, permanentlyDenied }

/// Camera and location access, as Unity AR needs them. Camera goes through
/// the Unity bridge (Android), location through geolocator.
class ArPermissions {
  const ArPermissions();

  /// Replaced in tests.
  static ArPermissions instance = const ArPermissions();

  Future<ArPermission> camera() async =>
      _parse(await UnityBridgeService.instance.cameraPermission());

  Future<ArPermission> requestCamera() async =>
      _parse(await UnityBridgeService.instance.requestCameraPermission());

  Future<ArPermission> location() async =>
      _fromGeolocator(await Geolocator.checkPermission());

  Future<ArPermission> requestLocation() async =>
      _fromGeolocator(await Geolocator.requestPermission());

  Future<void> openSettings() => Geolocator.openAppSettings();

  static ArPermission _parse(String status) => switch (status) {
        'granted' => ArPermission.granted,
        'permanentlyDenied' => ArPermission.permanentlyDenied,
        _ => ArPermission.denied,
      };

  static ArPermission _fromGeolocator(LocationPermission p) => switch (p) {
        LocationPermission.always ||
        LocationPermission.whileInUse =>
          ArPermission.granted,
        LocationPermission.deniedForever => ArPermission.permanentlyDenied,
        _ => ArPermission.denied,
      };
}

/// Wording of the dialogs, in one place (tests use it too).
class ArPermissionText {
  ArPermissionText._();

  static const explainTitle = 'Allow camera and location';
  static const explainBody =
      'AR navigation shows the way on top of your camera view, so it needs '
      'the camera. It also needs your location to know where you are on '
      'campus. Nothing is recorded or saved.';
  static const notNow = 'Not now';
  static const continueLabel = 'Continue';

  static const deniedTitle = "AR can't start";
  static String deniedBody(List<String> missing, {required bool settings}) =>
      'AR navigation needs ${missing.join(' and ')} access. '
      '${settings ? 'It was turned off for this app — turn it on in Settings, '
          'then try AR again.' : 'Allow it to use AR, or use the 2D map.'}';
  static const cancel = 'Cancel';
  static const tryAgain = 'Try again';
  static const openSettings = 'Open Settings';
}

enum _Next { retry, settings, cancel }

/// Asks for camera and location, with an explanation first, before Unity AR
/// opens. True only when both are granted; Unity must not open otherwise.
/// Asks nothing when both are already granted.
Future<bool> ensureArPermissions(BuildContext context,
    {ArPermissions? permissions}) async {
  final p = permissions ?? ArPermissions.instance;
  var camera = await p.camera();
  var location = await p.location();
  if (camera == ArPermission.granted && location == ArPermission.granted) {
    return true;
  }
  if (!context.mounted) return false;

  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text(ArPermissionText.explainTitle),
      content: const Text(ArPermissionText.explainBody),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(ArPermissionText.notNow)),
        TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(ArPermissionText.continueLabel)),
      ],
    ),
  );
  if (go != true) return false;

  while (true) {
    if (camera != ArPermission.granted) camera = await p.requestCamera();
    if (location != ArPermission.granted) location = await p.requestLocation();
    if (camera == ArPermission.granted && location == ArPermission.granted) {
      return true;
    }
    if (!context.mounted) return false;

    final settings = camera == ArPermission.permanentlyDenied ||
        location == ArPermission.permanentlyDenied;
    final missing = [
      if (camera != ArPermission.granted) 'camera',
      if (location != ArPermission.granted) 'location',
    ];
    final next = await showDialog<_Next>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(ArPermissionText.deniedTitle),
        content:
            Text(ArPermissionText.deniedBody(missing, settings: settings)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, _Next.cancel),
              child: const Text(ArPermissionText.cancel)),
          TextButton(
            onPressed: () =>
                Navigator.pop(ctx, settings ? _Next.settings : _Next.retry),
            style: TextButton.styleFrom(
                foregroundColor: AppColors.primaryMaroon),
            child: Text(settings
                ? ArPermissionText.openSettings
                : ArPermissionText.tryAgain),
          ),
        ],
      ),
    );
    switch (next) {
      case _Next.retry:
        continue;
      case _Next.settings:
        // Coming back from Settings is a new tap on AR, which checks again.
        await p.openSettings();
        return false;
      case _Next.cancel:
      case null:
        return false;
    }
  }
}
