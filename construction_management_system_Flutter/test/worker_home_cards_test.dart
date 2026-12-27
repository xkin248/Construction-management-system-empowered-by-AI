import 'package:buildsmart/screens/worker_dashboard_page.dart';
import 'package:buildsmart/screens/worker_common_task_page.dart';
import 'package:buildsmart/screens/worker_tasks_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/widgets/worker_common_task_card.dart';
import 'package:buildsmart/widgets/worker_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'project_id': 42});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  InterceptorsWrapper mockApi(List<RequestOptions> requests,
          {Map<String, dynamic>? attendance}) =>
      InterceptorsWrapper(onRequest: (options, handler) {
        requests.add(options);
        dynamic data = <String, dynamic>{};
        if (options.path == '/projects') {
          data = [
            {'project_id': 42, 'project_name': 'Site 42'}
          ];
        } else if (options.path == '/worker/task-board') {
          data = {
            'tasks': [
              {'task_id': 8, 'task_name': 'plumber', 'status': 'pending'}
            ]
          };
        } else if (options.path == '/common-tasks/today') {
          data = {
            'tasks': [
              {
                'instance_id': 1,
                'project_id': 42,
                'task_kind': 'housekeeping',
                'status': 'pending'
              }
            ]
          };
        } else if (options.path == '/attendance/worker/today' &&
            attendance != null) {
          data = attendance;
        } else if (options.path == '/auth/me') {
          data = {'worker_id': 1, 'name': 'Worker'};
        } else if (options.path.contains('outstanding')) {
          data = <dynamic>[];
        }
        handler.resolve(
            Response(requestOptions: options, data: data, statusCode: 200));
      });

  testWidgets('home hides daily and task preview cards and opens tasks',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final requests = <RequestOptions>[];
    final api = ApiService()..init();
    final interceptor = mockApi(requests);
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    int? tab;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WorkerDashboardPage(onNavigate: (index, _) => tab = index))));
    await tester.pumpAndSettle();
    expect(find.byType(WCommonTaskCard), findsNothing);
    expect(find.byType(WTaskRow), findsNothing);
    expect(find.text('plumber'), findsNothing);
    await tester.ensureVisible(find.text('ALL TASKS'));
    await tester.tap(find.text('ALL TASKS'));
    expect(tab, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('daily tasks remain reachable for the selected project',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final requests = <RequestOptions>[];
    final api = ApiService()..init();
    final interceptor = mockApi(requests);
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: WorkerTasksPage())));
    await tester.pumpAndSettle();
    expect(find.text('CLEAN UP'), findsOneWidget);
    await tester.tap(find.text('CLEAN UP'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkerCommonTaskPage), findsOneWidget);
    expect(
        requests
            .lastWhere((r) => r.path == '/common-tasks/today')
            .queryParameters['project_id'],
        42);
  });
  testWidgets('hides hours while checked in', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final started = DateTime.now().toUtc().subtract(const Duration(hours: 2));
    final interceptor = mockApi([], attendance: {
      'checked_in': true,
      'checked_out': false,
      'hours_today': 0,
      'attendance': {
        'attendance_id': 3,
        'status': 'checked_in',
        'check_in_time': started.toIso8601String()
      },
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerDashboardPage())));
    await tester.pumpAndSettle();
    expect(find.text('2.0h'), findsNothing);
    expect(find.text('HOURS'), findsNothing);
    expect(find.text('GPS'), findsNothing);
    expect(find.text('CHECK OUT'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('2.0h'), findsNothing);
    expect(find.text('HOURS'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hides recorded hours after checkout', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final interceptor = mockApi([], attendance: {
      'checked_in': false,
      'checked_out': true,
      'hours_today': 3.5,
      'attendance': {
        'attendance_id': 3,
        'status': 'checked_out',
        'check_in_time': '2026-12-27T08:00:00+08:00',
        'check_out_time': '2026-12-27T11:30:00+08:00'
      },
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerDashboardPage())));
    await tester.pumpAndSettle();
    expect(find.text('3.5h'), findsNothing);
    expect(find.text('HOURS'), findsNothing);
    expect(find.text('GPS'), findsNothing);
    expect(find.text('DONE'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
