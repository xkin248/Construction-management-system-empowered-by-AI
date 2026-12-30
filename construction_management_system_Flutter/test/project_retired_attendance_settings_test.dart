import 'package:buildsmart/screens/projects_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/widgets/attendance_time_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'project details default to overview and expose project attendance settings',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);

    final api = ApiService()..init();
    final requests = <String>[];
    final attendanceProjectIds = <Object?>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      if (options.path == '/attendance/today') {
        attendanceProjectIds.add(options.queryParameters['project_id']);
      }
      final dynamic data = switch (options.path) {
        '/projects' => <dynamic>[
            {'project_id': 7, 'project_name': 'Test site', 'progress': 0}
          ],
        '/attendance/projects/7/defaults' => {
            'check_in_start': '07:00',
            'check_in_end': '07:30',
            'break_start': '12:00',
            'break_end': '13:00',
            'check_out_start': '17:00',
            'check_out_end': '18:00',
          },
        '/attendance/today' => {
            'rows': <dynamic>[
              if (options.queryParameters['project_id'] == 7) ...[
                {
                  'worker_id': 11,
                  'name': 'Project Worker',
                  'today_status': 'present',
                  'check_in_time': '2026-12-30T07:00:00',
                },
                {
                  'worker_id': 12,
                  'name': 'Absent Worker',
                  'today_status': 'absent',
                },
              ] else
                {'worker_id': 99, 'name': 'Other Project Worker'},
            ],
          },
        '/projects/7/tasks' ||
        '/workers' ||
        '/common-tasks' ||
        '/files' ||
        '/inspections/foremen' ||
        '/inspections/roster' =>
          <dynamic>[],
        '/common-tasks/today' => {'tasks': <dynamic>[]},
        _ => throw StateError('Unexpected request: ${options.path}'),
      };
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));

    await tester
        .pumpWidget(const MaterialApp(home: ProjectDetailPage(projectId: 7)));
    await tester.pumpAndSettle();

    expect(find.text('Overview'), findsOneWidget);
    expect(find.text('Attendance'), findsOneWidget);
    expect(find.text('Project control'), findsOneWidget);
    expect(find.text('Project Worker'), findsNothing);

    await tester.tap(find.text('Attendance'));
    await tester.pumpAndSettle();
    expect(find.text('Project control'), findsNothing);
    expect(find.text('Attendance time'), findsOneWidget);
    expect(find.text('Start'), findsNWidgets(3));
    expect(find.text('End'), findsNWidgets(3));
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect(fields.map((field) => field.controller!.text).toList(),
        ['07:00', '07:30', '12:00', '13:00', '17:00', '18:00']);
    await tester.tap(find.descendant(
        of: find.byType(AttendanceTimeCard),
        matching: find.widgetWithText(TextButton, 'Edit')));
    await tester.pumpAndSettle();
    expect(find.text('Save'), findsOneWidget);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    expect(find.text('Project control'), findsOneWidget);
    expect(attendanceProjectIds, contains(7));
    expect(requests, contains('/attendance/projects/7/defaults'));
    expect(requests, isNot(contains('/settings')));
  });
}
