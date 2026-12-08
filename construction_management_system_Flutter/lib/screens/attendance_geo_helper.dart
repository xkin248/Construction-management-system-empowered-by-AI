import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../services/device_permission_service.dart';

/// Platform-safe wrapper for GPS location.
/// Returns null on web or if permission is denied.
class GeoHelper {
  /// Whether the device location service (GPS) is enabled.
  static Future<bool> isServiceEnabled() async {
    if (kIsWeb) return true;
    return Geolocator.isLocationServiceEnabled();
  }

  static Future<Map<String, double>?> getCurrentPosition() async {
    if (kIsWeb) return null;

    final permission = await DevicePermissionService.requestLocation();
    if (permission != DevicePermissionState.granted) return null;

    final pos = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
    );
    return {'lat': pos.latitude, 'lng': pos.longitude};
  }
}
