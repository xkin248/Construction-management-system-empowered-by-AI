import 'package:buildsmart/widgets/project_delete_confirmation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> open(WidgetTester tester, void Function(bool) result) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
          builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async =>
                      result(await confirmProjectDeletion(context, 'Site A')),
                  child: const Text('Open'),
                ),
              )),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('both confirmations are required', (tester) async {
    bool? result;
    await open(tester, (value) => result = value);
    expect(find.text('Delete project?'), findsOneWidget);
    expect(find.textContaining('tasks, attendance, files and photos'),
        findsOneWidget);
    expect(find.textContaining('Worker accounts will be kept'), findsOneWidget);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.text('Confirm deletion'), findsOneWidget);
    expect(find.textContaining('cannot be undone'), findsOneWidget);
    await tester.tap(find.text('Delete permanently'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('cancelling the first confirmation does not delete',
      (tester) async {
    bool? result;
    await open(tester, (value) => result = value);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  testWidgets('cancelling the final confirmation does not delete',
      (tester) async {
    bool? result;
    await open(tester, (value) => result = value);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });
}
