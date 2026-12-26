import 'package:buildsmart/screens/worker_dashboard_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ApproximateGps extends GeolocatorPlatform {
  ApproximateGps({this.mocked = false});
  final bool mocked;
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<Position> getCurrentPosition(
          {LocationSettings? locationSettings}) async =>
      Position(
          latitude: 3.14,
          longitude: 101.6869,
          timestamp: DateTime.now(),
          accuracy: 3000,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: 0,
          headingAccuracy: 0,
          speed: 0,
          speedAccuracy: 0,
          isMocked: mocked);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'project_id': 42});
    GoogleFonts.config.allowRuntimeFetching = false;
    ProjectCache.invalidate();
  });

  Future<void> setup(WidgetTester tester,
      {bool checkedIn = false,
      bool mocked = false,
      void Function(Map)? onCheckout}) async {
    final oldLocation = GeolocatorPlatform.instance;
    GeolocatorPlatform.instance = ApproximateGps(mocked: mocked);
    addTearDown(() => GeolocatorPlatform.instance = oldLocation);
    addTearDown(ProjectCache.invalidate);
    const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => 1);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var didCheckOut = false;
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (o, h) {
      dynamic data = <String, dynamic>{};
      if (o.path == '/projects') {
        data = [
          {'project_id': 42, 'project_name': 'Site', 'fence_radius': 5000}
        ];
      } else if (o.path == '/attendance/worker/today') {
        data = {
          'checked_in': checkedIn && !didCheckOut,
          'checked_out': didCheckOut,
          'attendance': checkedIn
              ? {
                  'attendance_id': 7,
                  'status': didCheckOut ? 'checked_out' : 'checked_in'
                }
              : null
        };
      } else if (o.path == '/attendance/worker/check-out') {
        onCheckout?.call(Map.from(o.data as Map));
        didCheckOut = true;
        data = {
          'status': 'checked_out',
          'check_out_time': '2026-12-27T18:00:00'
        };
      } else if (o.path == '/worker/task-board' ||
          o.path == '/common-tasks/today') {
        data = {'tasks': []};
      }
      h.resolve(Response(requestOptions: o, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerDashboardPage())));
    await tester.pumpAndSettle();
  }

  testWidgets('coarse location proceeds to camera consent', (tester) async {
    await setup(tester);
    await tester.tap(find.text('CHECK IN'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Open camera?'), findsOneWidget);
    expect(find.textContaining('within 50 m'), findsNothing);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('mock location is still blocked before the camera',
      (tester) async {
    await setup(tester, mocked: true);
    await tester.tap(find.text('CHECK IN'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Mock location detected'), findsOneWidget);
    expect(find.text('Open camera?'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('coarse location is forwarded on checkout', (tester) async {
    Map? submitted;
    await setup(tester,
        checkedIn: true, onCheckout: (data) => submitted = data);
    await tester.tap(find.text('CHECK OUT'));
    await tester.pumpAndSettle();
    expect(submitted?['accuracy_m'], 3000);
    expect(submitted?['lat'], 3.14);
    expect(submitted?['is_mock_location'], false);
    await tester.pumpWidget(const SizedBox());
  });
}
