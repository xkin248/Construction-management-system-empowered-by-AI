import 'package:buildsmart/models/file.dart';
import 'package:buildsmart/widgets/project_files_folders.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('project detail separates the four file categories',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime(2026);
    final files = [
      for (var i = 0; i < kFileCategories.length; i++)
        FileItem(
          fileId: i + 1,
          originalName: 'folder-$i.pdf',
          storedName: 'stored-$i',
          fileSize: 10,
          mimeType: 'application/pdf',
          fileCategory: kFileCategories[i],
          projectId: 7,
          createdAt: now,
          updatedAt: now,
        ),
    ];
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: ProjectFilesFolders(files: files))));
    await tester.pumpAndSettle();
    final labels = [
      'Daily Site Photo',
      'Drawings',
      'Delivery Order',
      'Request for Inspection'
    ];
    for (var i = 0; i < labels.length; i++) {
      await tester.tap(find.widgetWithText(ChoiceChip, labels[i]));
      await tester.pumpAndSettle();
      for (var j = 0; j < labels.length; j++) {
        expect(
            find.text('folder-$j.pdf'), i == j ? findsOneWidget : findsNothing);
      }
    }
  });
}
