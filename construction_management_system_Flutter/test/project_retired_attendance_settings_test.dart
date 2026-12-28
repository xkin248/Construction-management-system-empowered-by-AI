import 'package:buildsmart/screens/projects_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'project details do not expose or request attendance time settings',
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
        '/attendance/today' => {
            'workers': <dynamic>[],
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

    expect(find.text('Attendance'), findsNothing);
    expect(requests, isNot(contains('/settings')));
  });
}
