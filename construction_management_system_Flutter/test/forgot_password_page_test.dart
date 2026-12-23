import 'package:buildsmart/screens/forgot_password_page.dart';
import 'package:buildsmart/theme/app_theme.dart';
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
}
