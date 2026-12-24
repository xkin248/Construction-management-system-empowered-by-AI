import 'package:buildsmart/screens/task_detail_page.dart';
import 'package:buildsmart/screens/worker_task_detail_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/widgets/app_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
