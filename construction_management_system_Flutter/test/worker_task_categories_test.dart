import 'package:buildsmart/screens/worker_tasks_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({'project_id': 42});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('groups daily and assigned work by completion and rework',
      (tester) async {
    tester.view.physicalSize = const Size(360, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var dailyStatus = 'pending';
    var dailyProject = 0;
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/worker/task-board') {
        data = {
          'tasks': [
            {
              'task_id': 1,
              'task_name': 'Future work',
              'status': 'pending',
              'due_date': '2099-01-01'
            },
            {
              'task_id': 2,
              'task_name': 'Awaiting review',
              'status': 'submitted'
            },
            {'task_id': 3, 'task_name': 'Finished', 'status': 'approved'},
            {'task_id': 4, 'task_name': 'Fix this', 'status': 'rejected'},
          ]
        };
      } else {
        dailyProject = options.queryParameters['project_id'] as int;
        data = {
          'tasks': [
            {
              'instance_id': 11,
              'project_id': 42,
              'task_kind': 'toolbox',
              'status': 'pending'
            },
            {
              'instance_id': 12,
              'project_id': 42,
              'task_kind': 'housekeeping',
              'status': dailyStatus
            },
            {
              'instance_id': 13,
              'project_id': 42,
              'task_kind': 'inspection',
              'status': 'pending'
            },
            {
              'instance_id': 14,
              'project_id': 42,
              'task_kind': 'briefing',
              'status': 'pending'
            },
          ]
        };
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: WorkerTasksPage())));
    await tester.pumpAndSettle();
    expect(dailyProject, 42);
    expect(find.text('INCOMPLETE  4'), findsOneWidget);
    expect(find.text('COMPLETE  2'), findsOneWidget);
    expect(find.text('REQUEST REWORK  1'), findsOneWidget);
    expect(find.text('TAKE TOOLBOX'), findsOneWidget);
    expect(find.text('CLEAN UP'), findsOneWidget);
    expect(find.text('INSPECTION'), findsOneWidget);
    expect(find.text('Future work'), findsOneWidget);
    expect(find.text('BRIEFING'), findsNothing);
    expect(find.text('Fix this'), findsNothing);
    await tester.tap(find.text('REQUEST REWORK  1'));
    await tester.pumpAndSettle();
    expect(find.text('Fix this'), findsOneWidget);
    expect(find.text('Future work'), findsNothing);
    await tester.tap(find.text('COMPLETE  2'));
    await tester.pumpAndSettle();
    expect(find.text('Awaiting review'), findsOneWidget);
    expect(find.text('Finished'), findsOneWidget);
    expect(find.text('Submitted'), findsOneWidget);
    dailyStatus = 'done';
    await tester.drag(find.byType(ListView).last, const Offset(0, 350));
    await tester.pumpAndSettle();
    expect(find.text('COMPLETE  3'), findsOneWidget);
    expect(find.text('INCOMPLETE  3'), findsOneWidget);
    expect(find.text('CLEAN UP'), findsOneWidget);
  });

  testWidgets(
      'partial load failure is visible while assigned tasks remain usable',
      (tester) async {
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      if (options.path == '/common-tasks/today') {
        handler.reject(DioException(
            requestOptions: options, type: DioExceptionType.connectionError));
      } else {
        handler.resolve(Response(
            requestOptions: options,
            data: {
              'tasks': [
                {'task_id': 1, 'task_name': 'Assigned', 'status': 'pending'}
              ]
            },
            statusCode: 200));
      }
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: WorkerTasksPage())));
    await tester.pumpAndSettle();
    expect(find.text('SOME TASKS COULD NOT LOAD'), findsOneWidget);
    expect(find.text('Assigned'), findsOneWidget);
  });

  testWidgets(
      'switching projects does not retain the previous daily jobs on error',
      (tester) async {
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      if (options.path == '/worker/task-board') {
        handler.resolve(Response(
            requestOptions: options, data: {'tasks': []}, statusCode: 200));
      } else if (options.queryParameters['project_id'] == 42) {
        handler.resolve(Response(
            requestOptions: options,
            data: {
              'tasks': [
                {
                  'instance_id': 1,
                  'project_id': 42,
                  'task_kind': 'housekeeping',
                  'status': 'pending'
                }
              ]
            },
            statusCode: 200));
      } else {
        handler.reject(DioException(
            requestOptions: options, type: DioExceptionType.connectionError));
      }
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerTasksPage(active: true))));
    await tester.pumpAndSettle();
    expect(find.text('CLEAN UP'), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: WorkerTasksPage(active: false))));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('project_id', 99);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerTasksPage(active: true))));
    await tester.pumpAndSettle();
    expect(find.text('CLEAN UP'), findsNothing);
    expect(find.text('SOME TASKS COULD NOT LOAD'), findsOneWidget);
  });
}
