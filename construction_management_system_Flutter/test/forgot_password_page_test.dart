import 'dart:async';

import 'package:buildsmart/screens/forgot_password_page.dart';
import 'package:buildsmart/theme/app_theme.dart';
import 'package:buildsmart/widgets/app_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The recovery flow is deliberately two screens: step 1 collects the account
/// email, step 2 collects the code and the new password twice. These checks keep
/// the step contract honest without touching the network — the first step's
/// validation runs entirely on the client.
void main() {
  Widget wrap(Widget child) => MaterialApp(
        theme: buildAppTheme(),
        home: child,
      );

  testWidgets('opens on step 1 and asks for the account email', (tester) async {
    await tester.pumpWidget(wrap(const ForgotPasswordPage()));
    await tester.pumpAndSettle();

    expect(find.text('Step 1 of 2'), findsOneWidget);
    // Step 2 fields must not exist yet: no code, no password.
    expect(find.text('Verification code'), findsNothing);
    expect(find.text('New password'), findsNothing);
    expect(find.text('Confirm new password'), findsNothing);
  });

  testWidgets('rejects a missing email instead of calling the API',
      (tester) async {
    await tester.pumpWidget(wrap(const ForgotPasswordPage()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Send verification code'));
    await tester.pumpAndSettle();

    expect(
        find.text('Enter the email address you sign in with.'), findsOneWidget);
    // Still on step 1 — a rejected input never advances the flow.
    expect(find.text('Step 1 of 2'), findsOneWidget);
  });

  testWidgets('pre-fills the email typed on the sign-in form', (tester) async {
    await tester.pumpWidget(
        wrap(const ForgotPasswordPage(initialEmail: 'boss@site.com')));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.controller?.text, 'boss@site.com');
  });

  testWidgets('waits for sending and requires six digits before password entry',
      (tester) async {
    final request = Completer<void>();
    String? requestedEmail;
    await tester.pumpWidget(wrap(ForgotPasswordPage(
      initialEmail: 'worker@example.com',
      requestCode: (email) {
        requestedEmail = email;
        return request.future;
      },
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send verification code'));
    await tester.pump();
    expect(requestedEmail, 'worker@example.com');
    expect(find.text('Step 1 of 2'), findsOneWidget);
    expect(find.text('New password'), findsNothing);

    request.complete();
    await tester.pumpAndSettle();
    expect(find.text('Step 2 of 2'), findsOneWidget);
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.at(1)).enabled, false);
    expect(tester.widget<TextField>(fields.at(2)).enabled, false);
    final reset = find.widgetWithText(AppButton, 'Reset password');
    expect(tester.widget<AppButton>(reset).onPressed, isNull);

    await tester.enterText(fields.at(0), '12345');
    await tester.pump();
    expect(tester.widget<TextField>(fields.at(1)).enabled, false);
    await tester.enterText(fields.at(0), '123456');
    await tester.pump();
    expect(tester.widget<TextField>(fields.at(1)).enabled, true);
    expect(tester.widget<TextField>(fields.at(2)).enabled, true);
    expect(tester.widget<AppButton>(reset).onPressed, isNotNull);
  });

  testWidgets('a failed send request does not open password entry',
      (tester) async {
    await tester.pumpWidget(wrap(ForgotPasswordPage(
      initialEmail: 'worker@example.com',
      requestCode: (_) async => throw Exception('Network unavailable'),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send verification code'));
    await tester.pumpAndSettle();
    expect(find.text('Step 1 of 2'), findsOneWidget);
    expect(find.text('New password'), findsNothing);
  });
}
