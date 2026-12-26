import 'package:buildsmart/screens/worker_common_task_page.dart';
import 'package:buildsmart/screens/worker_task_detail_page.dart';
import 'package:buildsmart/screens/worker_toolbox_take_page.dart';
import 'package:buildsmart/theme/app_theme.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/task_upload_checkin.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('upload precheck verifies current check-in and project', () async {
    final api = ApiService()..init();
    Map response = {'checked_in': false, 'attendance': null};
    var offline = false;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      if (offline) {
        handler.reject(DioException(
            requestOptions: options, type: DioExceptionType.connectionError));
      } else {
        handler.resolve(
            Response(requestOptions: options, data: response, statusCode: 200));
      }
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    expect(await taskUploadCheckInError(projectId: 42), taskCheckInRequired);
    response = {
      'checked_in': true,
      'attendance': {'project_id': 9}
    };
    expect(await taskUploadCheckInError(projectId: 42), taskCheckInRequired);
    response = {
      'checked_in': true,
      'attendance': {'project_id': 42}
    };
    expect(await taskUploadCheckInError(projectId: 42), isNull);
    offline = true;
    expect(await taskUploadCheckInError(projectId: 42), contains('connection'));
  });

  testWidgets('daily task explains check-in before opening camera',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final requests = <String>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      handler.resolve(Response(
          requestOptions: options,
          data: {'checked_in': false, 'attendance': null},
          statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(const MaterialApp(
      home: WorkerCommonTaskPage(
          instanceId: 1, projectId: 42, kind: 'housekeeping'),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TAKE PHOTO'));
    await tester.pumpAndSettle();
    expect(find.text(taskCheckInRequired), findsOneWidget);
    expect(find.text('Open camera?'), findsNothing);
    expect(requests, ['/attendance/worker/today']);
  });
  testWidgets('task photo buttons check attendance before opening camera',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final requests = <String>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      final dynamic data = options.path == '/attendance/worker/today'
          ? {'checked_in': false, 'attendance': null}
          : options.path.endsWith('/logs')
              ? <dynamic>[]
              : {
                  'task_id': 9,
                  'task_name': 'Install',
                  'project_id': 42,
                  'status': 'in_progress',
                  'progress': 10
                };
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(
      scaffoldMessengerKey: scaffoldMessengerKey,
      home: const WorkerTaskDetailPage(taskId: 9),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload Progress Photo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(taskCheckInRequired), findsOneWidget);
    expect(find.text('Open camera?'), findsNothing);
    expect(requests, contains('/attendance/worker/today'));
    expect(requests.where((p) => p == '/tasks/9').length, 1);
  });
  testWidgets('daily toolbox checks attendance before saving tools',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final requests = <String>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      handler.resolve(Response(
          requestOptions: options,
          data: {'checked_in': false, 'attendance': null},
          statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(const MaterialApp(
      home: WorkerToolboxTakePage(dailyInstanceId: 1, projectId: 42),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Drill');
    await tester.tap(find.text('PHOTO & TAKE'));
    await tester.pumpAndSettle();
    expect(find.text(taskCheckInRequired), findsOneWidget);
    expect(find.text('Open camera?'), findsNothing);
    expect(requests, ['/attendance/worker/today']);
  });
}
