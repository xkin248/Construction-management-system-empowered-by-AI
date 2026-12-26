import 'package:buildsmart/screens/dashboard_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/widgets/dashboard/dashboard_live_cards.dart';
import 'package:buildsmart/widgets/dashboard/dashboard_checkin_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('manager dashboard does not show or request daily jobs',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    final requested = <String>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requested.add(options.path);
      final dynamic data = switch (options.path) {
        '/projects' => <dynamic>[],
        '/auth/me' => {'user_type': 'manager', 'name': 'Manager'},
        '/dashboard/kpi' => {'total_workers': 0},
        '/attendance/today' => {'workers': <dynamic>[]},
        '/attendance/weekly-stats' => {'days': <dynamic>[]},
        '/attendance/manager/today' => <String, dynamic>{},
        _ => <String, dynamic>{},
      };
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: DashboardPage())));
    await tester.pumpAndSettle();
    expect(find.byType(CommonTasksTodayCard), findsNothing);
    expect(find.byType(LiveAttendancePanel), findsNothing);
    expect(find.byType(DashboardAlertsPanel), findsNothing);
    expect(find.byType(ManagerCheckInCard), findsNothing);
    expect(requested, isNot(contains('/attendance/manager/today')));
    expect(find.byType(LiveProjectStatusCard), findsOneWidget);
    expect(requested, isNot(contains('/common-tasks/today')));
    expect(
        find.text('AI progress prediction', skipOffstage: false), findsNothing);
    expect(requested.where((path) => path.contains('/progress-prediction')),
        isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
