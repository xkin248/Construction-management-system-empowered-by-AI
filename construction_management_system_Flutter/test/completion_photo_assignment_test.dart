import 'package:buildsmart/screens/task_detail_page.dart';
import 'package:buildsmart/screens/worker_task_detail_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/widgets/app_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('requesting rework sends its required reason', (tester) async {
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 4,
      'project_id': 7,
      'task_name': 'Paint wall',
      'status': 'submitted',
      'priority': 'medium',
      'assigned_workers': <dynamic>[],
    };
    Map? review;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/tasks/4/review') {
        review = Map.from(options.data as Map);
        task['status'] = 'rejected';
        data = task;
      } else if (options.path == '/tasks/4') {
        data = task;
      } else if (options.path == '/workers' ||
          options.path == '/tasks/4/logs') {
        data = <dynamic>[];
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Request rework'));
    await tester.tap(find.text('Request rework'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Fix the paint');
    await tester.tap(find.text('Request rework').last);
    await tester.pumpAndSettle();
    expect(review?['decision'], 'rejected');
    expect(review?['reason'], 'Fix the paint');
  });

  testWidgets('submitted task can be approved from task details',
      (tester) async {
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 3,
      'project_id': 7,
      'task_name': 'Finish wall',
      'status': 'submitted',
      'priority': 'medium',
      'assigned_workers': <Map<String, dynamic>>[],
    };
    String? decision;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/tasks/3/review') {
        decision = (options.data as Map)['decision'] as String?;
        task['status'] = decision;
        data = task;
      } else if (options.path == '/tasks/3') {
        data = task;
      } else if (options.path == '/workers' ||
          options.path == '/tasks/3/logs') {
        data = [];
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Approve'));
    await tester.tap(find.text('Approve'));
    await tester.pumpAndSettle();
    expect(decision, 'approved');
    expect(find.text('Approve'), findsNothing);
  });

  testWidgets('manager can designate a worker without replacing the task crew',
      (tester) async {
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 1,
      'project_id': 7,
      'task_name': 'Finish wall',
      'status': 'in_progress',
      'priority': 'medium',
      'progress': 40,
      'assigned_workers': <Map<String, dynamic>>[],
    };
    int? chosenWorker;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/tasks/1/completion-assignee') {
        chosenWorker = (options.data as Map)['worker_id'] as int?;
        task['completion_assignee_worker_id'] = chosenWorker;
        task['assigned_workers'] = [
          {'worker_id': 5, 'name': 'Ali'}
        ];
        data = task;
      } else if (options.path == '/tasks/1') {
        data = task;
      } else if (options.path == '/tasks/1/logs') {
        data = [];
      } else if (options.path == '/workers') {
        data = [
          {'worker_id': 5, 'project_id': 7, 'name': 'Ali'}
        ];
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose worker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ali').last);
    await tester.pumpAndSettle();
    expect(chosenWorker, 5);
    expect(find.text('Ali'), findsWidgets);
  });

  testWidgets('another worker cannot submit the designated completion photo',
      (tester) async {
    final api = ApiService()..init();
    final task = <String, dynamic>{
      'task_id': 2,
      'project_id': 7,
      'task_name': 'Finish wall',
      'status': 'in_progress',
      'priority': 'medium',
      'progress': 40,
      'completion_assignee_worker_id': 5,
      'can_submit_completion': false,
    };
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      final data = options.path.endsWith('/logs') ? <dynamic>[] : task;
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: WorkerTaskDetailPage(taskId: 2)));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(AppButton, 'Mark as Completed');
    expect(tester.widget<AppButton>(button).onPressed, isNull);
    expect(
        find.text(
            'Your manager assigned another worker to submit the completion photo.'),
        findsOneWidget);
  });
}
