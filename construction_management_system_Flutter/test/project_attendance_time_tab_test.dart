import 'package:buildsmart/screens/projects_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/widgets/attendance_time_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('attendance settings are shown in the Attendance tab only',
      (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    final requests = <String>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      final dynamic data = switch (options.path) {
        '/projects' => <dynamic>[
            {'project_id': 7, 'project_name': 'Test site', 'progress': 0}
          ],
        '/settings' => {
            'check_in_start': '08:00',
            'check_in_end': '10:30',
            'break_start': '12:00',
            'break_end': '13:00',
            'check_out_start': '15:00',
            'check_out_end': '17:00',
          },
        '/attendance/today' => {
            'workers': [
              {'worker_id': 1, 'name': 'Ali'}
            ]
          },
        '/common-tasks/today' => {'tasks': []},
        '/projects/7/tasks' ||
        '/workers' ||
        '/common-tasks' ||
        '/files' ||
        '/inspections/foremen' ||
        '/inspections/roster' =>
          [],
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
    expect(find.byType(AttendanceTimeCard), findsNothing);
    expect(find.text('Attendance'), findsOneWidget,
        reason:
            '${requests.join(', ')} | ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).join(' | ')}');
    await tester.tap(find.text('Attendance'));
    await tester.pumpAndSettle();
    expect(find.byType(AttendanceTimeCard), findsOneWidget);
    expect(find.text('Check-in 08:00–10:30'), findsOneWidget);
    expect(find.text('Ali'), findsNothing);
    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    expect(find.byType(AttendanceTimeCard), findsNothing);
  });
}
