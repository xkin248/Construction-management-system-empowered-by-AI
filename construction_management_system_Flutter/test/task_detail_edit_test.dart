import 'package:buildsmart/screens/task_detail_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'manager edits task details without replacing untouched crew or history',
      (tester) async {
    final api = ApiService()..init();
    ProjectCache.invalidate();
    final task = <String, dynamic>{
      'task_id': 1,
      'project_id': 7,
      'task_name': 'Install electrical wiring',
      'description': 'Original',
      'priority': 'medium',
      'status': 'in_progress',
      'progress': 40,
      'trade': 'skilled worker',
      'required_specialty': 'electrical',
      'started_at': '2025-01-01T09:00:00',
      'due_date': '2025-01-10',
      'assigned_workers': [
        {'worker_id': 3, 'name': 'Worker', 'trade': 'skilled worker'}
      ],
    };
    Map<String, dynamic>? submitted;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.method == 'PUT' && options.path == '/tasks/1') {
        submitted = Map<String, dynamic>.from(options.data as Map);
        task.addAll(submitted!);
        data = task;
      } else if (options.path == '/tasks/1') {
        data = task;
      } else if (options.path == '/tasks/1/logs') {
        data = [];
      } else if (options.path == '/projects') {
        data = [
          {'project_id': 7, 'project_name': 'Site'}
        ];
      } else if (options.path == '/workers') {
        data = [
          {'worker_id': 3, 'name': 'Worker', 'trade': 'skilled worker'}
        ];
      } else if (options.path == '/attendance/today') {
        data = {'rows': []};
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() {
      api.dio.interceptors.remove(interceptor);
      ProjectCache.invalidate();
    });

    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit task'));
    await tester.pumpAndSettle();
    expect(find.text('Edit Task'), findsOneWidget);
    final nameField = find.byType(TextFormField).first;
    await tester.enterText(nameField, 'Install new electrical wiring');
    final save = find.text('Save Changes');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(submitted?['task_name'], 'Install new electrical wiring');
    expect(submitted?['required_specialty'], 'electrical');
    expect(submitted?.containsKey('worker_ids'), false);
    expect(submitted?.containsKey('started_at'), false);
    expect(submitted?.containsKey('progress'), false);
    expect(find.text('Install new electrical wiring'), findsOneWidget);
  });
}
