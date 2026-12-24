import 'package:buildsmart/screens/projects_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/widgets/tasks/task_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('task list completion button assigns a photo worker',
      (tester) async {
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 12,
      'project_id': 7,
      'task_name': 'Paint wall',
      'status': 'pending',
      'priority': 'medium',
      'assigned_workers': <dynamic>[],
    };
    var directStatusUpdates = 0;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/tasks/12') {
        if (options.method == 'PUT') directStatusUpdates++;
        data = task;
      } else if (options.path == '/tasks/12/logs') {
        data = <dynamic>[];
      } else if (options.path == '/workers') {
        data = <dynamic>[];
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(MaterialApp(home: Scaffold(body: TaskCard(task: task))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Assign photo'));
    await tester.pumpAndSettle();
    expect(find.text('Who will take the completion photo?'), findsOneWidget);
    expect(find.text('No workers in this project.'), findsOneWidget);
    expect(directStatusUpdates, 0);
  });

  testWidgets(
      'project checkmark opens worker selection without completing task',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 11,
      'project_id': 7,
      'task_name': 'Install wiring',
      'status': 'pending',
      'priority': 'medium',
      'assigned_workers': [],
    };
    final project = <String, dynamic>{
      'project_id': 7,
      'project_name': 'Test site',
      'status': 'planning',
      'location_address': 'Test',
      'progress': 0,
    };
    int? assigned;
    var directStatusUpdates = 0;
    final requests = <String>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      dynamic data;
      switch (options.path) {
        case '/projects':
          data = <dynamic>[project];
          break;
        case '/projects/7/tasks':
          data = [task];
          break;
        case '/tasks/11':
          if (options.method == 'PUT') directStatusUpdates++;
          data = task;
          break;
        case '/tasks/11/completion-assignee':
          assigned = (options.data as Map)['worker_id'] as int?;
          task['completion_assignee_worker_id'] = assigned;
          task['assigned_workers'] = [
            {'worker_id': 5, 'name': 'Ali'}
          ];
          data = task;
          break;
        case '/tasks/11/logs':
          data = [];
          break;
        case '/workers':
          data = [
            {'worker_id': 5, 'project_id': 7, 'name': 'Ali'}
          ];
          break;
        case '/attendance/today':
          data = {'workers': []};
          break;
        case '/common-tasks/today':
          data = {'tasks': []};
          break;
        case '/common-tasks':
        case '/files':
        case '/inspections/foremen':
        case '/inspections/roster':
          data = [];
          break;
        case '/settings':
          data = {};
          break;
        default:
          throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(const MaterialApp(home: ProjectDetailPage(projectId: 7)));
    await tester.pumpAndSettle();
    expect(find.text('Tasks'), findsOneWidget,
        reason:
            '${requests.join(', ')} | ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).join(' | ')}');
    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Completion photo / review'));
    await tester.pumpAndSettle();
    expect(find.text('Who will take the completion photo?'), findsOneWidget);
    await tester.tap(find.text('Ali').last);
    await tester.pumpAndSettle();
    expect(assigned, 5);
    expect(directStatusUpdates, 0);
    expect(task['status'], 'pending');
  });
}
