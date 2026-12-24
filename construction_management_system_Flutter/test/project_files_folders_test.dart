import 'package:buildsmart/screens/files_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/services/project_scope.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('new project has four empty folders scoped to the project',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    ProjectCache.invalidate();
    ProjectScope.select(null);
    final requests = <Map<String, dynamic>>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      if (options.path == '/projects') {
        data = [
          {'project_id': 7, 'project_name': 'New Project'}
        ];
      } else if (options.path == '/files') {
        requests.add(Map<String, dynamic>.from(options.queryParameters));
        data = [];
      } else {
        throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() {
      api.dio.interceptors.remove(interceptor);
      ProjectCache.invalidate();
      ProjectScope.select(null);
    });
    await tester
        .pumpWidget(const MaterialApp(home: FilesPage(initialProjectId: 7)));
    await tester.pumpAndSettle();
    for (final label in [
      'Daily Site Photo',
      'Drawings',
      'Delivery Order',
      'Request for Inspection'
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(requests.last['project_id'], 7);
    expect(requests.last['file_category'], 'daily_site_photo');
    await tester.tap(find.text('Drawings'));
    await tester.pumpAndSettle();
    expect(requests.last['project_id'], 7);
    expect(requests.last['file_category'], 'drawings');
    await tester.tap(find.byType(DropdownButton<int?>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All Projects').last);
    await tester.pumpAndSettle();
    expect(requests.last['project_id'], isNull);
    expect(requests.last['file_category'], 'drawings');
  });

  testWidgets('a failed folder switch never shows the previous folder files',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    ProjectCache.invalidate();
    ProjectScope.select(null);
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      if (options.path == '/files' &&
          options.queryParameters['file_category'] == 'drawings') {
        handler.reject(DioException(
            requestOptions: options, type: DioExceptionType.connectionError));
        return;
      }
      final dynamic data = options.path == '/projects'
          ? [
              {'project_id': 7, 'project_name': 'New Project'}
            ]
          : [
              {
                'file_id': 1,
                'original_name': 'site-photo.jpg',
                'file_category': 'daily_site_photo',
                'project_id': 7,
                'mime_type': 'image/jpeg',
              }
            ];
      handler.resolve(
          Response(requestOptions: options, data: data, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() {
      api.dio.interceptors.remove(interceptor);
      ProjectCache.invalidate();
      ProjectScope.select(null);
    });
    await tester
        .pumpWidget(const MaterialApp(home: FilesPage(initialProjectId: 7)));
    await tester.pumpAndSettle();
    expect(find.text('site-photo.jpg'), findsOneWidget);
    await tester.tap(find.text('Drawings'));
    await tester.pumpAndSettle();
    expect(find.text('site-photo.jpg'), findsNothing);
  });
}
