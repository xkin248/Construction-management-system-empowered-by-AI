import 'package:buildsmart/screens/projects_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'projects of every status remain searchable without status buttons',
      (tester) async {
    tester.view.physicalSize = const Size(480, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      handler.resolve(Response(requestOptions: options, statusCode: 200, data: [
        {'id': 1, 'project_name': 'Alpha site', 'status': 'planning'},
        {'id': 2, 'project_name': 'Beta site', 'status': 'completed'},
      ]));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));

    await tester.pumpWidget(const MaterialApp(home: ProjectsPage()));
    await tester.pumpAndSettle();
    expect(find.text('Alpha site'), findsOneWidget);
    expect(find.text('Beta site'), findsOneWidget);
    expect(find.text('All'), findsNothing);
    expect(find.text('Planning'), findsNothing);
    expect(find.text('Active'), findsNothing);
    expect(find.text('Completed'), findsNothing);

    await tester.enterText(find.byType(TextField), 'beta');
    await tester.pumpAndSettle();
    expect(find.text('Alpha site'), findsNothing);
    expect(find.text('Beta site'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
