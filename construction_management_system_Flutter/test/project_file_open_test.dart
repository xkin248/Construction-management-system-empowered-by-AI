import 'package:buildsmart/models/file.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/widgets/project_file_preview.dart';
import 'package:buildsmart/widgets/project_files_folders.dart';
import 'package:buildsmart/widgets/signed_file_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('project document opens a preview and uses authorized link',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final requests = <String>[];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.path);
      handler.reject(DioException(
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: 403),
          type: DioExceptionType.badResponse));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    final document = FileItem.fromJson({
      'file_id': 787,
      'original_name': 'plan.pdf',
      'mime_type': 'application/pdf',
      'file_category': 'drawings',
      'project_id': 7,
    });
    await tester.pumpWidget(MaterialApp(
      home:
          Scaffold(body: ProjectFilesFolders(files: [document], projectId: 7)),
    ));
    await tester.tap(find.text('Drawings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('plan.pdf'));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectFilePreview), findsOneWidget);
    await tester.tap(find.text('Download / Open'));
    await tester.pumpAndSettle();
    expect(requests, contains('/files/787/download-link'));
    expect(
        find.textContaining('Check your connection or access'), findsOneWidget);
  });

  testWidgets('project image opens image preview', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      handler.reject(DioException(requestOptions: options));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    final image = FileItem.fromJson({
      'file_id': 788,
      'original_name': 'site.jpg',
      'mime_type': 'image/jpeg',
      'file_category': 'daily_site_photo',
      'project_id': 7,
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ProjectFilesFolders(files: [image], projectId: 7)),
    ));
    await tester.tap(find.text('site.jpg'));
    await tester.pumpAndSettle();
    expect(find.byType(SignedFileImage), findsOneWidget);
    expect(find.text('Preview unavailable.'), findsOneWidget);
    expect(find.text('Download / Open'), findsOneWidget);
  });
}
