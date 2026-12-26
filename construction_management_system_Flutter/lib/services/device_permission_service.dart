import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart' as permission;

/// Result of asking the operating system for access to sensitive hardware.
///
/// This is deliberately separate from obtaining a position or capturing a
/// photo. A caller must get an explicit [granted] result before accessing the
/// corresponding sensor or user data.
enum DevicePermissionState {
  granted,
  denied,
  permanentlyDenied,
  serviceDisabled,
  unsupported,
}

/// Centralised permission gate for location and camera access.
class DevicePermissionService {
  DevicePermissionService._();

  static Future<DevicePermissionState> requestLocation() async {
    if (kIsWeb) {
      // The browser requests consent when geolocation is first accessed.
      // A timeout prevents an unavailable GPS fix from leaving the UI stuck.
      try {
        final status = await Geolocator.requestPermission()
            .timeout(const Duration(seconds: 20));
        return switch (status) {
          LocationPermission.always ||
          LocationPermission.whileInUse =>
            DevicePermissionState.granted,
          _ => DevicePermissionState.denied,
        };
      } catch (_) {
        return DevicePermissionState.denied;
      }
    }

    if (!await Geolocator.isLocationServiceEnabled()) {
      return DevicePermissionState.serviceDisabled;
    }
    var status = await permission.Permission.locationWhenInUse.status;
    if (status.isDenied) {
      status = await permission.Permission.locationWhenInUse.request();
    }
    return _fromStatus(status);
  }

  static Future<DevicePermissionState> requestCamera() async {
    // The browser requests camera permission when live capture starts,
    // after the user has agreed to take a photo.
    if (kIsWeb) return DevicePermissionState.granted;

    var status = await permission.Permission.camera.status;
    if (status.isDenied) {
      status = await permission.Permission.camera.request();
    }
    return _fromStatus(status);
  }

  static Future<bool> openAppSettings() => permission.openAppSettings();

  static Future<bool> openLocationSettings() =>
      Geolocator.openLocationSettings();

  static DevicePermissionState _fromStatus(permission.PermissionStatus status) {
    if (status.isGranted || status.isLimited) {
      return DevicePermissionState.granted;
    }
    if (status.isPermanentlyDenied || status.isRestricted) {
      return DevicePermissionState.permanentlyDenied;
    }
    return DevicePermissionState.denied;
  }
}
