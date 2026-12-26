import 'package:buildsmart/services/app_settings.dart';
import 'package:buildsmart/widgets/attendance_time_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final settings = <String, String>{
    'check_in_start': '08:00',
    'check_in_end': '10:30',
    'break_start': '12:00',
    'break_end': '13:00',
    'check_out_start': '15:00',
    'check_out_end': '17:00',
  };

  testWidgets('shows configured times, supports cancel and saves edits',
      (tester) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    AppSettings.lang.value = 'en';
    Map<String, String>? submitted;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      child: AttendanceTimeCard(
          settings: settings,
          onSave: (values) async {
            submitted = values;
            return values;
          }),
    ))));
    expect(find.text('Check-in 08:00–10:30'), findsOneWidget);
    expect(find.text('Break 12:00–13:00'), findsOneWidget);
    expect(find.text('Check-out 15:00–17:00'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField).first).readOnly,
        isTrue);

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '09:15');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Check-in 08:00–10:30'), findsOneWidget);
    expect(submitted, isNull);

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '09:15');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(submitted?['check_in_start'], '09:15');
    expect(submitted?['break_end'], '13:00');
    expect(find.text('Check-in 09:15–10:30'), findsOneWidget);
  });

  testWidgets('invalid times and failed saves do not leave edit mode',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var attempts = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
      child: AttendanceTimeCard(
          settings: settings,
          onSave: (values) async {
            attempts++;
            throw StateError('offline');
          }),
    ))));
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '25:00');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(attempts, 0);
    expect(find.text('Enter times as HH:MM (24-hour).'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '09:00');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(find.text('Could not save. Please try again.'), findsOneWidget);
    expect(find.text('Check-in 08:00–10:30'), findsOneWidget);
  });
}
