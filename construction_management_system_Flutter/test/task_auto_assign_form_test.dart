import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/widgets/task_form.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('new task shows guidance and works when attendance fails',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    final requests = <String>[];
    Map? matchParams;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      if (options.path == '/attendance/today') {
        handler.reject(DioException(
            requestOptions: options, type: DioExceptionType.connectionError));
        return;
      }
      final dynamic data;
      if (options.path == '/projects') {
        data = [
          {'project_id': 7, 'project_name': 'Site'}
        ];
      } else if (options.path == '/workers' ||
          options.path == '/ai/tasks/match') {
        if (options.path == '/ai/tasks/match') {
          matchParams = Map.from(options.queryParameters);
        }
        data = [
          {
            'worker_id': 1,
            'project_id': 7,
            'name': 'Ali',
            'trade': 'general worker'
          }
        ];
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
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
    final button = find.text('AI Auto-Assign');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter a task title first'), findsOneWidget);
    expect(find.textContaining('Attendance is unavailable or loading'),
        findsOneWidget);
    await tester.ensureVisible(find.byType(TextFormField).first);
    await tester.enterText(
        find.byType(TextFormField).first, 'General site cleanup');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(requests, contains('/ai/tasks/match'));
    expect(matchParams?['required_trade'], 'any');
    expect(find.text('Selected 1 / 1'), findsOneWidget);
    expect(find.textContaining('Recommendation applied'), findsOneWidget);
  });

  testWidgets('one click selects required headcount and saves all requirements',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    Map? matchParams;
    Map? matchContext;
    Map? saved;
    Map? workerParams;
    final workers = <dynamic>[
      {
        'worker_id': 1,
        'project_id': 8,
        'name': 'Ali',
        'trade': 'skilled worker'
      },
      {
        'worker_id': 2,
        'project_id': 7,
        'name': 'Bala',
        'trade': 'skilled worker'
      },
      {
        'worker_id': 3,
        'project_id': 7,
        'name': 'Chris',
        'trade': 'skilled worker'
      },
    ];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/projects') {
        data = <dynamic>[
          {'project_id': 7, 'project_name': 'Site'}
        ];
      } else if (options.path == '/workers') {
        workerParams = Map.from(options.queryParameters);
        data = workers;
      } else if (options.path == '/attendance/today') {
        data = {'rows': <dynamic>[]};
      } else if (options.path == '/ai/tasks/match') {
        matchParams = Map.from(options.queryParameters);
        matchContext = Map.from(options.data as Map);
        data = workers;
      } else if (options.path == '/tasks/9' && options.method == 'PUT') {
        saved = Map.from(options.data as Map);
        data = {};
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    final task = <String, dynamic>{
      'task_id': 9,
      'project_id': 7,
      'task_name': 'Install wiring',
      'description': 'Electrical wiring in building',
      'trade': 'skilled worker',
      'required_specialty': 'electrical',
      'required_workers': 2,
      'assigned_workers': <dynamic>[],
    };
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => showDialog<void>(
                          context: context,
                          builder: (_) => TaskForm(task: task)),
                      child: const Text('Open')),
                ))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final button = find.text('AI Auto-Assign');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(matchParams?['required_trade'], 'skilled worker');
    expect(matchParams?['required_specialty'], 'electrical');
    expect(matchContext?['task_name'], 'Install wiring');
    expect(matchContext?['description'], 'Electrical wiring in building');
    expect(matchParams?['auto_select'], true);
    expect(workerParams?.containsKey('project_id'), false,
        reason:
            'Auto-assign uses the full Attendance roster, not just this project');
    expect(find.text('Selected 2 / 2'), findsOneWidget);
    final descriptionField = find.byType(TextFormField).at(1);
    await tester.ensureVisible(descriptionField);
    await tester.enterText(descriptionField, 'Changed to plumbing');
    await tester.ensureVisible(find.text('Save Changes'));
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();
    expect(saved, isNull,
        reason: 'Changed requirements must not save stale AI picks');
    await tester.ensureVisible(descriptionField);
    await tester.enterText(descriptionField, 'Electrical wiring in building');
    await tester.ensureVisible(find.text('Save Changes'));
    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();
    expect(saved?['required_workers'], 2);
    expect(saved?['worker_ids'], [1, 2]);
    expect(saved?['auto_assignment'], isTrue);
  });
}
