import 'package:buildsmart/services/photo_capture.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('cancelling never requests camera access', (tester) async {
    PhotoCaptureException? error;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
          onPressed: () async {
            try {
              await PhotoCapture.takeSelfie(context);
            } on PhotoCaptureException catch (e) {
              error = e;
            }
          },
          child: const Text('Start'),
        );
      })),
    ));
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.text('Allow the camera to take an attendance selfie?'),
        findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(error?.cancelled, isTrue);
  });

  testWidgets('evidence capture requires explicit agreement', (tester) async {
    bool? accepted;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) {
        return TextButton(
          onPressed: () async {
            accepted = await confirmCameraCapture(context, selfie: false);
          },
          child: const Text('Start'),
        );
      })),
    ));
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.text('Allow the camera to take a photo for this record?'),
        findsOneWidget);
    expect(accepted, isNull);
    await tester.tap(find.text('Allow and take photo'));
    await tester.pumpAndSettle();
    expect(accepted, isTrue);
  });
}
