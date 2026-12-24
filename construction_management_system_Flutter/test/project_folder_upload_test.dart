import 'dart:typed_data';

import 'package:buildsmart/services/api_service.dart';
import 'package:buildsmart/widgets/project_files_folders.dart';
import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FakePicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async =>
      FilePickerResult([
        PlatformFile(
            name: 'drawing.pdf',
            size: 4,
            bytes: Uint8List.fromList([1, 2, 3, 4]))
      ]);
}

void main() {
  testWidgets('project upload sends selected folder and project',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    FilePicker.platform = FakePicker();
    final api = ApiService()..init();
    Map<String, String>? fields;
    var uploaded = false;
    final interceptor = InterceptorsWrapper(onRequest: (options, handler) {
      expect(options.path, '/files/upload');
      fields =
          Map<String, String>.fromEntries((options.data as FormData).fields);
      handler.resolve(
          Response(requestOptions: options, data: {}, statusCode: 200));
    });
    api.dio.interceptors.insert(0, interceptor);
    addTearDown(() => api.dio.interceptors.remove(interceptor));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ProjectFilesFolders(
      files: const [],
      projectId: 7,
      onUploaded: () => uploaded = true,
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload file'));
    await tester.pumpAndSettle();
    expect(find.text('Choose folder'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Drawings').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose file'));
    await tester.pumpAndSettle();
    expect(fields?['project_id'], '7');
    expect(fields?['file_category'], 'drawings');
    expect(uploaded, isTrue);
    expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Drawings'))
            .selected,
        isTrue);
  });
}
