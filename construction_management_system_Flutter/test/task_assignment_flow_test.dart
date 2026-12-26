import 'package:buildsmart/screens/task_detail_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/widgets/task_form.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('creating a task does not select or request workers',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    final requests = <String>[];
    Map? submitted;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      dynamic data;
      if (options.path == '/projects') {
        data = [
          {'project_id': 7, 'project_name': 'Site'}
        ];
      } else if (options.path == '/tasks' && options.method == 'POST') {
        submitted = Map.from(options.data as Map);
        data = {'task_id': 9};
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => showDialog<void>(
                          context: context,
                          builder: (_) => const TaskForm(initialProjectId: 7)),
                      child: const Text('Open')),
                ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('ASSIGNMENT'), findsNothing);
    expect(find.text('AI Auto-Assign'), findsNothing);
    await tester.enterText(
        find.byType(TextFormField).first, 'Install electrical wiring');
    final specialty = find.ancestor(
        of: find.text('Select specialty'),
        matching: find.byType(DropdownButtonFormField<String>));
    await tester.ensureVisible(specialty);
    await tester.tap(specialty);
    await tester.pumpAndSettle();
    await tester.tap(find.text('None').last);
    await tester.pumpAndSettle();
    final create = find.text('Create Task');
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(submitted?['task_name'], 'Install electrical wiring');
    expect(submitted?.containsKey('worker_ids'), false);
    expect(submitted?.containsKey('auto_assignment'), false);
    expect(requests, isNot(contains('/workers')));
    expect(requests, isNot(contains('/attendance/today')));
  });

  testWidgets('task details manually assigns project workers', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 9,
      'project_id': 7,
      'task_name': 'Install wiring',
      'status': 'pending',
      'assigned_workers': []
    };
    Map? submitted;
    final workerQueries = <Map>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/workers') {
        workerQueries.add(Map.from(options.queryParameters));
        data = [
          {'worker_id': 3, 'name': 'Henry', 'trade': 'skilled worker'}
        ];
      } else if (options.path == '/tasks/9/logs') {
        data = [];
      } else if (options.path == '/tasks/9' && options.method == 'PUT') {
        submitted = Map.from(options.data as Map);
        data = task;
      } else if (options.path == '/tasks/9') {
        data = task;
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task)));
    await tester.pumpAndSettle();
    final assign = find.text('Assign Worker');
    await tester.ensureVisible(assign);
    await tester.tap(assign);
    await tester.pumpAndSettle();
    expect(find.text('Henry'), findsOneWidget);
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Assignment (1)'));
    await tester.pumpAndSettle();
    expect(submitted?['worker_ids'], [3]);
    expect(workerQueries, isNotEmpty);
    expect(workerQueries.every((query) => query['project_id'] == 7), isTrue);
    expect(find.text('Henry'), findsOneWidget);
  });
}
