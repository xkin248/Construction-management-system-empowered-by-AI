import 'package:buildsmart/services/device_permission_service.dart';
import 'package:buildsmart/widgets/location_permission_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('GPS off offers settings and retries only after user action',
      (tester) async {
    var enabled = false;
    var opened = 0;
    DevicePermissionState? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
          onPressed: () async {
            result = await requestLocationWithPrompt(
              context,
              requestLocation: () async => enabled
                  ? DevicePermissionState.granted
                  : DevicePermissionState.serviceDisabled,
              openSettings: () async {
                opened++;
                enabled = true;
                return true;
              },
            );
          },
          child: const Text('Locate'),
        );
      })),
    ));
    await tester.tap(find.text('Locate'));
    await tester.pumpAndSettle();
    expect(find.text('Enable GPS'), findsOneWidget);
    await tester.tap(find.text('Open location settings'));
    await tester.pump();
    expect(opened, 1);
    expect(result, isNull);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(result, DevicePermissionState.granted);
  });

  testWidgets('cancelling GPS prompt does not open settings', (tester) async {
    var opened = false;
    DevicePermissionState? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
          onPressed: () async {
            result = await requestLocationWithPrompt(
              context,
              requestLocation: () async =>
                  DevicePermissionState.serviceDisabled,
              openSettings: () async {
                opened = true;
                return true;
              },
            );
          },
          child: const Text('Locate'),
        );
      })),
    ));
    await tester.tap(find.text('Locate'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(opened, isFalse);
    expect(result, DevicePermissionState.serviceDisabled);
  });
}
