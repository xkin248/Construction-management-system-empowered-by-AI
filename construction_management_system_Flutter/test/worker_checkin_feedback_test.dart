import 'dart:async';
import 'package:buildsmart/screens/worker_dashboard_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
    ProjectCache.invalidate();
  });

  testWidgets('check-in explains when there is no assigned project',
      (tester) async {
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (o, h) {
      dynamic data = <String, dynamic>{};
      if (o.path == '/projects') {
        data = <dynamic>[];
      }
      if (o.path == '/worker/task-board' || o.path == '/common-tasks/today') {
        data = {'tasks': []};
      }
      h.resolve(Response(requestOptions: o, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    addTearDown(ProjectCache.invalidate);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerDashboardPage())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CHECK IN'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No project is selected'), findsOneWidget);
    expect(find.text('OUTSIDE SITE'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('attendance load failure gives retry and recovers',
      (tester) async {
    var fail = true;
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (o, h) {
      if (o.path == '/attendance/worker/today' && fail) {
        h.reject(DioException(
            requestOptions: o, type: DioExceptionType.connectionError));
        return;
      }
      dynamic data = <String, dynamic>{};
      if (o.path == '/projects') {
        data = <dynamic>[];
      }
      if (o.path == '/worker/task-board' || o.path == '/common-tasks/today') {
        data = {'tasks': []};
      }
      h.resolve(Response(requestOptions: o, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    addTearDown(ProjectCache.invalidate);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerDashboardPage())));
    await tester.pumpAndSettle();
    expect(find.text('RETRY ATTENDANCE'), findsOneWidget);
    expect(find.textContaining('Could not load attendance'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('RETRY ATTENDANCE'));
    await tester.pumpAndSettle();
    expect(find.text('CHECK IN'), findsOneWidget);
    expect(find.textContaining('Could not load attendance'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('slow project request does not delay attendance loading',
      (tester) async {
    final projects = Completer<void>();
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (o, h) async {
      dynamic data = <String, dynamic>{};
      if (o.path == '/projects') {
        await projects.future;
        data = <dynamic>[];
      }
      if (o.path == '/worker/task-board' || o.path == '/common-tasks/today') {
        data = {'tasks': []};
      }
      h.resolve(Response(requestOptions: o, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    addTearDown(ProjectCache.invalidate);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerDashboardPage())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('LOADING PROJECTS'), findsOneWidget);
    projects.complete();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('project load failure offers a visible retry', (tester) async {
    var failProjects = true;
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (o, h) {
      if (o.path == '/projects' && failProjects) {
        h.reject(DioException(
            requestOptions: o, type: DioExceptionType.connectionError));
        return;
      }
      dynamic data = <String, dynamic>{};
      if (o.path == '/projects') {
        data = [
          {'project_id': 42, 'project_name': 'Site 42'}
        ];
      }
      if (o.path == '/worker/task-board' || o.path == '/common-tasks/today') {
        data = {'tasks': []};
      }
      h.resolve(Response(requestOptions: o, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    addTearDown(ProjectCache.invalidate);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: WorkerDashboardPage())));
    await tester.pumpAndSettle();
    expect(find.text('RETRY PROJECTS'), findsOneWidget);
    expect(find.textContaining('Could not load your projects'), findsOneWidget);
    failProjects = false;
    await tester.tap(find.text('RETRY PROJECTS'));
    await tester.pumpAndSettle();
    expect(find.text('CHECK IN'), findsOneWidget);
    expect(find.textContaining('Could not load your projects'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
