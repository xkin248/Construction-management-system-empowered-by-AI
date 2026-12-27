import 'package:buildsmart/screens/dashboard_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/app_settings.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/services/project_scope.dart';
import 'package:buildsmart/widgets/dashboard/dashboard_kpi_cards.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

void main() {
  testWidgets('dashboard worker total follows the attendance project scope',
      (tester) async {
    final previousFontFetching = GoogleFonts.config.allowRuntimeFetching;
    final previousLanguage = AppSettings.lang.value;
    GoogleFonts.config.allowRuntimeFetching = false;
    AppSettings.lang.value = 'en';
    ProjectScope.select(null);
    ProjectCache.invalidate();
    tester.view.physicalSize = const Size(1000, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() {
      GoogleFonts.config.allowRuntimeFetching = previousFontFetching;
      AppSettings.lang.value = previousLanguage;
      ProjectScope.select(null);
      ProjectCache.invalidate();
    });

    final scopes = <dynamic>[];
    final api = ApiService()..init();
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      final dynamic data = switch (options.path) {
        '/dashboard/kpi' => {'total_workers': 99},
        '/attendance/today' => () {
            final project = options.queryParameters['project_id'];
            scopes.add(project);
            return {
              'total': project == null ? 50 : 5,
              'present': 0,
              'late': 0,
              'rows': <dynamic>[],
            };
          }(),
        '/projects' => [
            {
              'project_id': 7,
              'project_name': 'Shared Site',
              'status': 'planning'
            }
          ],
        '/attendance/weekly-stats' => {'days': <dynamic>[]},
        '/auth/me' => {'name': 'Manager'},
        _ => throw StateError('Unexpected request: ${options.path}'),
      };
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));

    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: DashboardPage())));
    await tester.pumpAndSettle();
    KpiCard workerCard() => tester.widget<KpiCard>(find.byWidgetPredicate(
        (widget) => widget is KpiCard && widget.label == 'Total Workers'));
    expect(workerCard().value, '50');
    expect(scopes.last, isNull);

    ProjectScope.select(7);
    await tester.pumpAndSettle();
    expect(scopes.last, 7);
    expect(workerCard().value, '5');

    ProjectScope.select(null);
    await tester.pumpAndSettle();
    expect(scopes.last, isNull);
    expect(workerCard().value, '50');
    await tester.pumpWidget(const SizedBox());
  });
}
