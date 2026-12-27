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

  testWidgets('manual assignment lists and saves workers from all projects',
      (tester) async {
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
          {'worker_id': 3, 'name': 'Henry', 'trade': 'skilled worker'},
          if (!options.queryParameters.containsKey('project_id'))
            {'worker_id': 4, 'name': 'Ali', 'trade': 'foreman'},
        ];
      } else if (options.path == '/tasks/9/logs') {
        data = [];
      } else if (options.path == '/tasks/9' && options.method == 'PUT') {
        submitted = Map.from(options.data as Map);
        task['status'] = 'in_progress';
        task['progress'] = 0;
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
    expect(find.text('Ali'), findsOneWidget);
    await tester.tap(find.text('Add').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Assignment (1)'));
    await tester.pumpAndSettle();
    expect(submitted?['worker_ids'], [4]);
    expect(submitted?['status'], 'in_progress');
    expect(submitted?['progress'], 0);
    expect(find.text('IN PROGRESS'), findsOneWidget);
    expect(find.text('PENDING'), findsNothing);
    expect(workerQueries, isNotEmpty);
    expect(workerQueries.every((query) => !query.containsKey('project_id')),
        isTrue);
    expect(find.text('Ali'), findsOneWidget);
  });
  testWidgets('closing assignment sheet during save keeps task page open',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 21,
      'project_id': 7,
      'task_name': 'Water',
      'status': 'pending',
      'assigned_workers': []
    };
    RequestInterceptorHandler? pending;
    RequestOptions? pendingOptions;
    var saves = 0;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      if (options.path == '/tasks/21' && options.method == 'PUT') {
        saves++;
        pending = handler;
        pendingOptions = options;
        return;
      }
      final dynamic data = options.path == '/workers'
          ? [
              {'worker_id': 3, 'name': 'Henry', 'trade': 'skilled worker'}
            ]
          : options.path.endsWith('/logs')
              ? <dynamic>[]
              : task;
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Assign Worker'));
    await tester.tap(find.text('Assign Worker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Assignment (1)'));
    await tester.pumpAndSettle();
    expect(saves, 1);
    expect(
        tester
            .widget<ElevatedButton>(
                find.widgetWithText(ElevatedButton, 'Save Assignment (1)'))
            .onPressed,
        isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    pending!.resolve(Response(
        requestOptions: pendingOptions!,
        statusCode: 200,
        data: {...task, 'status': 'in_progress', 'progress': 0}));
    await tester.pumpAndSettle();
    expect(find.byType(TaskDetailPage), findsOneWidget);
    expect(find.text('IN PROGRESS'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'assignment response after leaving page does not update disposed state',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 22,
      'project_id': 7,
      'task_name': 'Water',
      'status': 'pending',
      'assigned_workers': []
    };
    RequestInterceptorHandler? pending;
    RequestOptions? pendingOptions;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      if (options.path == '/tasks/22' && options.method == 'PUT') {
        pending = handler;
        pendingOptions = options;
        return;
      }
      final dynamic data = options.path == '/workers'
          ? [
              {'worker_id': 3, 'name': 'Henry', 'trade': 'skilled worker'}
            ]
          : options.path.endsWith('/logs')
              ? <dynamic>[]
              : task;
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Assign Worker'));
    await tester.tap(find.text('Assign Worker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Assignment (1)'));
    await tester.pumpAndSettle();
    expect(pending, isNotNull);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Other page'))));
    await tester.pumpAndSettle();
    pending!.resolve(Response(
        requestOptions: pendingOptions!,
        statusCode: 200,
        data: {...task, 'status': 'in_progress', 'progress': 0}));
    await tester.pumpAndSettle();
    expect(find.text('Other page'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
