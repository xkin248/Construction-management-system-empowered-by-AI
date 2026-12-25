import 'package:buildsmart/screens/worker_register_page.dart';
import 'package:buildsmart/services/app_settings.dart';
import 'package:buildsmart/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  for (final width in [360.0, 900.0]) {
    testWidgets('registration marks IC required at width $width',
        (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      AppSettings.lang.value = 'en';
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(),
        home: const WorkerRegisterPage(),
      ));
      await tester.pumpAndSettle();
      expect(find.text('IC Number (required)'), findsOneWidget);
      expect(find.text('IC Number (optional)'), findsNothing);
    });
  }
}
