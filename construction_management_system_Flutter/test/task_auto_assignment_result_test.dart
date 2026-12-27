import 'package:buildsmart/screens/task_detail_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('existing task displays assignment reasons and undo uses receipt',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    var assigned = false;
    var started = false;
    Map? undoPayload;
    Map task() => {
          'task_id': 9,
          'project_id': 7,
          'task_name': 'Plumber',
          'status': started ? 'in_progress' : 'pending',
          'progress': 0,
          'required_workers': 1,
          'required_specialty': 'plumbing',
          'assigned_workers': assigned
              ? [
                  {'worker_id': 5, 'name': 'Ali', 'trade': 'skilled worker'}
                ]
              : [],
        };
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/workers') {
        data = [
          {'worker_id': 5, 'name': 'Ali', 'trade': 'skilled worker'}
        ];
      } else if (options.path == '/tasks/9/logs') {
        data = started
            ? [
                {
                  'log_id': 1,
                  'note': 'Task started after auto-assignment',
                  'from_status': 'pending',
                  'to_status': 'in_progress'
                }
              ]
            : [];
      } else if (options.path == '/tasks/9') {
        if (options.method == 'PUT') {
          expect((options.data as Map)['status'], 'in_progress');
          started = true;
        }
        data = task();
      } else if (options.path == '/ai/tasks/auto-assign') {
        assigned = true;
        data = {
          'assignments': [
            {
              'task_id': 9,
              'assigned_worker_ids': [5],
              'undo_assignment_links': [44],
              'undo_worker_ids': [5],
              'undo_progress_log_id': 0,
              'undo_status': 'pending',
              'undo_progress': 0,
              'detected_specialty': 'plumbing',
              'specialty_source': 'task_text',
              'suggested_workers': [
                {
                  'worker_id': 5,
                  'name': 'Ali',
                  'trade': 'skilled worker',
                  'matched_specialty': 'plumbing',
                  'active_task_count': 2,
                  'other_project_task_count': 1,
                }
              ]
            }
          ]
        };
      } else if (options.path == '/tasks/9/auto-assignment/undo') {
        undoPayload = Map.from(options.data as Map);
        assigned = false;
        data = {'status': 'ok'};
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(home: TaskDetailPage(task: task())));
    await tester.pumpAndSettle();
    final button = find.text('Auto Assign Worker');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Workers auto-assigned'), findsOneWidget);
    expect(find.text('From task title/description: plumbing'), findsOneWidget);
    expect(find.text('Specialty match: plumbing'), findsOneWidget);
    expect(
        find.text('2 unfinished tasks · 1 in other projects'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(undoPayload?['assignment_links'], [44]);
    expect(undoPayload?['worker_ids'], [5]);
    expect(undoPayload?['progress_log_id'], 1);
    expect(undoPayload?['status'], 'in_progress');
    expect(assigned, false);
  });

  testWidgets('shortage dialog shows required, found and reason',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final task = {
      'task_id': 10,
      'project_id': 7,
      'task_name': 'Plumber',
      'status': 'pending',
      'required_workers': 3,
      'required_specialty': 'plumbing',
      'assigned_workers': [],
    };
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/workers' || options.path == '/tasks/10/logs') {
        data = [];
      } else if (options.path == '/tasks/10') {
        data = task;
      } else if (options.path == '/ai/tasks/auto-assign') {
        data = {
          'assignments': [
            {
              'task_id': 10,
              'skipped': true,
              'skip_reason': 'Need 3; found 1; short by 2: not enough workers.',
              'required_count': 3,
              'eligible_count': 1,
              'skill_eligible_count': 1,
              'detected_specialty': 'plumbing',
            }
          ]
        };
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
    final button = find.text('Auto Assign Worker');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Not auto-assigned'), findsOneWidget);
    expect(
        find.textContaining('Need 3 · found 1 · short by 2'), findsOneWidget);
    expect(
        find.textContaining('Not enough workers meet the required skill level'),
        findsOneWidget);
  });
}
