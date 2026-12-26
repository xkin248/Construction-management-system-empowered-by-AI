import 'package:buildsmart/services/app_settings.dart';
import 'package:buildsmart/widgets/dashboard/dashboard_quick_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('add worker shortcut has a translated label and opens action',
      (tester) async {
    final previousLanguage = AppSettings.lang.value;
    addTearDown(() => AppSettings.lang.value = previousLanguage);
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: QuickActionsCard(
          onNewTask: () {},
          onAddWorker: () => taps++,
          onNotifications: () {},
        ),
      ),
    ));
    for (final entry in {
      'en': 'Add worker',
      'zh': '添加工人',
      'ms': 'Tambah pekerja',
    }.entries) {
      AppSettings.lang.value = entry.key;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QuickActionsCard(
            onNewTask: () {},
            onAddWorker: () => taps++,
            onNotifications: () {},
          ),
        ),
      ));
      await tester.pump();
      expect(find.text(entry.value), findsOneWidget);
      expect(find.text('dash.actionAddWorker'), findsNothing);
      await tester.tap(find.text(entry.value));
    }
    expect(taps, 3);
  });
}
