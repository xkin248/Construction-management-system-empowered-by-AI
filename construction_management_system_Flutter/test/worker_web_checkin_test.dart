import 'dart:async';
import 'package:buildsmart/screens/attendance_geo_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

class FakeBrowserLocation extends GeolocatorPlatform {
  FakeBrowserLocation(this.result);
  final Future<Position> Function() result;
  int positionCalls = 0;
  int permissionCalls = 0;
  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) {
    positionCalls++;
    return result();
  }

  @override
  Future<LocationPermission> requestPermission() async {
    permissionCalls++;
    return LocationPermission.whileInUse;
  }
}

void main() {
  Future<void> mount(WidgetTester tester, FakeBrowserLocation location,
      void Function(GeoFix?, Object?) complete) async {
    final original = GeolocatorPlatform.instance;
    GeolocatorPlatform.instance = location;
    addTearDown(() => GeolocatorPlatform.instance = original);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      return TextButton(
          onPressed: () async {
            try {
              complete(
                  await GeoHelper.getCurrentFix(context, browserOverride: true),
                  null);
            } catch (error) {
              complete(null, error);
            }
          },
          child: const Text('Locate'));
    }))));
  }

  testWidgets(
      'browser obtains one real location fix without a duplicate request',
      (tester) async {
    final location = FakeBrowserLocation(() async => Position(
        longitude: 101,
        latitude: 3,
        timestamp: DateTime.now(),
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0));
    GeoFix? fix;
    await mount(tester, location, (value, _) => fix = value);
    await tester.tap(find.text('Locate'));
    await tester.pump();
    expect(location.positionCalls, 1);
    expect(location.permissionCalls, 0);
    expect(fix?.lat, 3);
    expect(fix?.lng, 101);
    expect(fix?.accuracy, 5);
  });

  testWidgets('browser permission denial has an actionable message',
      (tester) async {
    final location = FakeBrowserLocation(
        () => Future.error(const PermissionDeniedException('denied')));
    Object? error;
    await mount(tester, location, (_, failure) => error = failure);
    await tester.tap(find.text('Locate'));
    await tester.pump();
    expect(error, isA<GeoFixException>());
    expect(error.toString(), contains('Location access is blocked'));
  });

  testWidgets('browser location timeout ends the wait', (tester) async {
    final location = FakeBrowserLocation(() => Completer<Position>().future);
    Object? error;
    await mount(tester, location, (_, failure) => error = failure);
    await tester.tap(find.text('Locate'));
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(error, isA<GeoFixException>());
    expect(error.toString(), contains('Location timed out'));
  });
}
