import 'package:permission_handler/permission_handler.dart';

/// Runtime permissions the permission screens depend on.
///
/// The permission screens are part of the wireframe interface: in
/// mock mode (no live services injected, e.g. screenshots/tests)
/// they navigate without touching the platform. In the real app the
/// citizen home injects [PermissionHandlerGateway] so "While using
/// the app" issues the real Android request and a denial lands on
/// the recovery screen. Tests inject a fake gateway.
abstract class PermissionGateway {
  /// Whether camera access is already granted, without asking.
  /// Android remembers the citizen's choice, so an already-granted
  /// permission must never show a prompt again.
  Future<bool> cameraGranted();

  /// Whether location access is already granted, without asking.
  Future<bool> locationGranted();

  /// Requests camera access via the official system popup; true
  /// when granted (or limited).
  Future<bool> requestCamera();

  /// Requests location access; true when granted (or limited).
  Future<bool> requestLocation();

  /// Opens the Android app-settings page; true when it opened.
  Future<bool> openSettings();
}

/// Real implementation backed by permission_handler.
class PermissionHandlerGateway implements PermissionGateway {
  const PermissionHandlerGateway();

  @override
  Future<bool> cameraGranted() async {
    final status = await Permission.camera.status;
    return status.isGranted || status.isLimited;
  }

  @override
  Future<bool> locationGranted() async {
    final status = await Permission.locationWhenInUse.status;
    return status.isGranted || status.isLimited;
  }

  @override
  Future<bool> requestCamera() async {
    final status = await Permission.camera.request();
    return status.isGranted || status.isLimited;
  }

  @override
  Future<bool> requestLocation() async {
    final status = await Permission.locationWhenInUse.request();
    return status.isGranted || status.isLimited;
  }

  @override
  Future<bool> openSettings() => openAppSettings();
}
