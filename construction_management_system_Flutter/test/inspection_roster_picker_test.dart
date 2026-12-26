import 'package:buildsmart/screens/projects_page.dart';
import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/services/project_cache.dart';
import 'package:buildsmart/widgets/tasks/assign_worker_tile.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('manager chooses only foremen for project inspection',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ProjectCache.invalidate();
    addTearDown(ProjectCache.invalidate);
    final api = ApiService()..init();
    Map? submitted;
    var allProjectsRequested = false;
    var returnUnconfirmed = false;
    var rejectCrossProject = false;
    List roster = [];
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      dynamic data;
      switch (options.path) {
        case '/projects':
          data = <dynamic>[
            {'project_id': 7, 'project_name': 'Site', 'progress': 0}
          ];
          break;
        case '/settings':
          data = <String, dynamic>{};
          break;
        case '/attendance/today':
          if (options.queryParameters['project_id'] == null) {
            allProjectsRequested = true;
            data = {
              'rows': [
                {
                  'worker_id': 3,
                  'name': 'Sam',
                  'trade': 'foreman',
                  'project_id': 8,
                  'today_status': 'absent'
                },
                {
                  'worker_id': 4,
                  'name': 'Alex',
                  'trade': 'skilled worker',
                  'project_id': 8,
                  'today_status': 'present'
                },
                {
                  'worker_id': 5,
                  'name': 'Pat',
                  'trade': 'foreman',
                  'project_id': 8,
                  'today_status': 'absent'
                },
              ]
            };
          } else {
            data = {'rows': []};
          }
          break;
        case '/common-tasks/today':
          data = {'tasks': []};
          break;
        case '/inspections/foremen':
          data = [];
          break;
        case '/inspections/roster':
          if (options.method == 'PUT') {
            submitted = Map.from(options.data as Map);
            if (rejectCrossProject) {
              handler.reject(DioException(
                requestOptions: options,
                response: Response(
                    requestOptions: options,
                    statusCode: 422,
                    data: {'detail': 'worker(s) not in this project: 3'}),
                type: DioExceptionType.badResponse,
              ));
              return;
            }
            if (returnUnconfirmed) {
              data = [];
              break;
            }
            roster = [
              {'worker_id': 5, 'worker_name': null, 'is_active': true}
            ];
          }
          data = roster;
          break;
        case '/projects/7/tasks':
        case '/workers':
        case '/common-tasks':
        case '/files':
          data = [];
          break;
        default:
          throw StateError('Unexpected request: ${options.path}');
      }
      handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: data));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester
        .pumpWidget(const MaterialApp(home: ProjectDetailPage(projectId: 7)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Common Tasks'));
    await tester.pumpAndSettle();
    final assign = find.text('Assign foremen');
    await tester.ensureVisible(assign);
    await tester.tap(assign);
    await tester.pumpAndSettle();
    expect(allProjectsRequested, isTrue);
    expect(find.text('Sam'), findsOneWidget);
    expect(find.text('Foreman'), findsNWidgets(2));
    expect(find.text('Alex'), findsNothing);
    expect(find.textContaining('Choose one foreman'), findsOneWidget);
    final sam =
        find.ancestor(of: find.text('Sam'), matching: find.byType(WorkerTile));
    final pat =
        find.ancestor(of: find.text('Pat'), matching: find.byType(WorkerTile));
    await tester.tap(find.descendant(of: sam, matching: find.text('Add')));
    await tester.pumpAndSettle();
    expect(find.text('Save Assignment (1)'), findsOneWidget);
    await tester.tap(find.descendant(of: pat, matching: find.text('Add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Assignment (1)'));
    await tester.pumpAndSettle();
    expect(submitted?['project_id'], 7);
    expect(submitted?['worker_ids'], [5]);
    expect(find.text('Success!'), findsOneWidget);
    expect(find.text('Pat has been assigned as the inspection foreman.'),
        findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Pat'), findsOneWidget);
    expect(find.text('No foreman on the roster yet'), findsNothing);
    returnUnconfirmed = true;
    final assignAgain = find.text('Assign foremen');
    await tester.ensureVisible(assignAgain);
    await tester.tap(assignAgain);
    await tester.pumpAndSettle();
    final samAgain =
        find.ancestor(of: find.text('Sam'), matching: find.byType(WorkerTile));
    await tester.tap(find.descendant(of: samAgain, matching: find.text('Add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Assignment (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Success!'), findsNothing);
    expect(find.text('Could not confirm the assignment. Please try again.'),
        findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Pat'), findsOneWidget);
    rejectCrossProject = true;
    await tester.tap(find.text('Assign foremen'));
    await tester.pumpAndSettle();
    final samRejected =
        find.ancestor(of: find.text('Sam'), matching: find.byType(WorkerTile));
    await tester
        .tap(find.descendant(of: samRejected, matching: find.text('Add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save Assignment (1)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('server needs to be updated'), findsOneWidget);
    expect(find.text('Success!'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester
        .pumpWidget(const MaterialApp(home: ProjectDetailPage(projectId: 7)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Common Tasks'));
    await tester.pumpAndSettle();
    expect(find.text('Pat'), findsOneWidget);
    expect(find.text('No foreman on the roster yet'), findsNothing);
  });
}
