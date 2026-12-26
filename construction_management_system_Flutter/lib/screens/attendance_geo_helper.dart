import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';

import '../services/device_permission_service.dart';
import '../services/app_settings.dart';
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
  static Future<GeoFix?> getCurrentFix(
    BuildContext context, {
    @visibleForTesting bool? browserOverride,
  }) async {
    // On the web, getCurrentPosition itself triggers the browser permission
    // prompt. Calling requestPermission first requests an extra position and
    // can stall before the high-accuracy request even begins.
    if (!(browserOverride ?? kIsWeb)) {
      final permission = await requestLocationWithPrompt(context);
      if (permission != DevicePermissionState.granted) return null;
    }

    late final Position pos;
    try {
      pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      ).timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw GeoFixException(AppSettings.t(
        'Location timed out. Turn on your phone location, move to an open area, and try again.',
        '定位超时。请开启手机定位，移到开阔地方后重试。',
        'Lokasi tamat masa. Hidupkan lokasi telefon, pergi ke kawasan terbuka dan cuba lagi.',
      ));
    } on PermissionDeniedException {
      throw GeoFixException(AppSettings.t(
        'Location access is blocked. Allow location for this website in your browser and phone settings.',
        '定位权限被阻止。请在浏览器和手机设置中允许此网站使用定位。',
        'Akses lokasi disekat. Benarkan lokasi untuk laman ini dalam tetapan pelayar dan telefon.',
      ));
    } catch (_) {
      throw GeoFixException(AppSettings.t(
        'Location is unavailable. Turn on phone location and allow it for this website, then try again.',
        '无法定位。请开启手机定位并允许此网站使用定位，然后重试。',
        'Lokasi tidak tersedia. Hidupkan lokasi telefon dan benarkan akses laman ini, kemudian cuba lagi.',
      ));
    }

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

/// A user-readable reason why a real location fix could not be obtained.
class GeoFixException implements Exception {
  const GeoFixException(this.message);
  final String message;
  @override
  String toString() => message;
}
