import 'package:buildsmart/screens/attendance_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('month view omits the notice and can load seven-day data',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      final dynamic data = switch (options.path) {
        '/projects' => <dynamic>[],
        '/attendance/today' => {'rows': <dynamic>[]},
        '/attendance/weekly-stats' => {
            'days': [
              {
                'weekday': 'Mon',
                'date': '2026-12-21',
                'present_workers': 2,
                'check_in_count': 2
              }
            ]
          },
        _ => throw StateError('Unexpected request: ${options.path}'),
      };
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: AttendancePage())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('This Month'));
    await tester.pumpAndSettle();
    expect(find.text('Month totals are not available yet'), findsNothing);
    expect(find.text('Verified 7-day window'), findsOneWidget);
    await tester.tap(find.text('Load now'));
    await tester.pumpAndSettle();
    expect(find.text('2026-12-21'), findsOneWidget);
    expect(find.textContaining('7-day view'), findsOneWidget);
  });
}
