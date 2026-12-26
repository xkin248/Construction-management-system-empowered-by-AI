import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';

import '../services/device_permission_service.dart';
import '../widgets/location_permission_prompt.dart';

/// Platform-safe wrapper for GPS location.
/// Uses the device or browser location after the user grants permission.
class GeoHelper {
  /// Whether the device location service (GPS) is enabled.
  static Future<bool> isServiceEnabled() async {
    if (kIsWeb) return true;
    return Geolocator.isLocationServiceEnabled();
  }

  static Future<Map<String, double>?> getCurrentPosition(
      BuildContext context) async {
    final fix = await getCurrentFix(context);
    if (fix == null) return null;
    return {'lat': fix.lat, 'lng': fix.lng};
  }

  /// Same fix as [getCurrentPosition] but keeps the anti-fraud signals the
  /// backend validates (`accuracy_m`, `is_mock_location`), so check-in/out
  /// callers never have to query the GPS twice.
  static Future<GeoFix?> getCurrentFix(BuildContext context) async {
    final permission = await requestLocationWithPrompt(context);
    if (permission != DevicePermissionState.granted) return null;

    final pos = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
    );
    return GeoFix(
      lat: pos.latitude,
      lng: pos.longitude,
      accuracy: pos.accuracy,
      isMocked: pos.isMocked,
    );
  }
}

/// A single GPS fix plus the anti-fraud signals reported to the backend.
class GeoFix {
  const GeoFix({
    required this.lat,
    required this.lng,
    this.accuracy,
    this.isMocked = false,
  });

  final double lat;
  final double lng;

  /// Horizontal accuracy radius in metres (`Position.accuracy`).
  final double? accuracy;

  /// `Position.isMocked` — true when the OS says a fake-GPS provider fed us.
  final bool isMocked;
}
