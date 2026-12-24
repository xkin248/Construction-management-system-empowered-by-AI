import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

import '../l10n/app_strings.dart';
import '../models/file.dart';
import '../services/app_settings.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import 'file_tiles.dart';
import 'project_file_preview.dart';

/// The project detail's Files tab shows one category at a time, including
/// empty categories. File rows have already been scoped to this project.
class ProjectFilesFolders extends StatefulWidget {
  const ProjectFilesFolders(
      {super.key, required this.files, this.projectId, this.onUploaded});

  final List<FileItem> files;
  final int? projectId;
  final VoidCallback? onUploaded;

  @override
  State<ProjectFilesFolders> createState() => _ProjectFilesFoldersState();
}

class _ProjectFilesFoldersState extends State<ProjectFilesFolders> {
  String _category = kFileCategories.first;
  bool _uploading = false;

  Future<void> _upload() async {
    if (_uploading || widget.projectId == null) return;
    var selectedCategory = _category;
    final category = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
                title: Text(
                    AppSettings.t('Choose folder', '选择文件夹', 'Pilih folder')),
                content: DropdownButtonFormField<String>(
                  initialValue: selectedCategory,
                  decoration: InputDecoration(
                      labelText: AppSettings.t('Folder', '文件夹', 'Folder')),
                  items: kFileCategories
                      .map((c) =>
                          DropdownMenuItem(value: c, child: Text(_label(c))))
                      .toList(),
                  onChanged: (value) {
                    if (value != null)
                      setDialogState(() => selectedCategory = value);
                  },
                ),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(AppSettings.t('Cancel', '取消', 'Batal'))),
                  ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, selectedCategory),
                      child: Text(
                          AppSettings.t('Choose file', '选择文件', 'Pilih fail'))),
                ],
              )),
    );
    if (category == null || !mounted) return;
    setState(() => _uploading = true);
    try {
      final selection = await FilePicker.platform.pickFiles(withData: true);
      if (!mounted || selection == null || selection.files.isEmpty) return;
      final file = selection.files.single;
      if (file.bytes == null || file.bytes!.isEmpty) {
        toast(AppSettings.t('Could not read the selected file.', '无法读取所选文件。',
            'Tidak dapat membaca fail.'));
        return;
      }
      await ApiService().uploadFileBytes(file.bytes!, file.name,
          pid: widget.projectId, category: category);
      if (!mounted) return;
      setState(() => _category = category);
      toast(AppSettings.t('File uploaded.', '文件已上传。', 'Fail dimuat naik.'));
      widget.onUploaded?.call();
    } catch (_) {
      if (mounted)
        toast(AppSettings.t('Upload failed. Please try again.', '上传失败，请重试。',
            'Muat naik gagal. Sila cuba lagi.'));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  String _label(String category) {
    switch (category) {
      case 'drawings':
        return AppStrings.t('files.cat.drawings');
      case 'delivery_order':
        return AppStrings.t('files.cat.deliveryOrder');
      case 'request_for_inspection':
        return AppStrings.t('files.cat.requestForInspection');
      default:
        return AppStrings.t('files.cat.dailySitePhoto');
    }
  }

  @override
  Widget build(BuildContext context) {
    final files =
        widget.files.where((file) => file.fileCategory == _category).toList();
    return Column(children: [
      if (widget.projectId != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Align(
              alignment: Alignment.centerRight,
              child: ElevatedButton.icon(
                onPressed: _uploading ? null : _upload,
                icon: _uploading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.upload_file_rounded),
                label: Text(_uploading
                    ? AppSettings.t('Uploading...', '正在上传...', 'Memuat naik...')
                    : AppSettings.t('Upload file', '上传文件', 'Muat naik fail')),
              )),
        ),
      SizedBox(
        height: 56,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: kFileCategories.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, index) {
            final category = kFileCategories[index];
            return ChoiceChip(
              label: Text(_label(category)),
              selected: _category == category,
              onSelected: (_) => setState(() => _category = category),
            );
          },
        ),
      ),
      Expanded(
        child: files.isEmpty
            ? ListView(padding: const EdgeInsets.all(16), children: [
                sectionCard(
                    child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(AppSettings.t(
                    'No files in this folder.',
                    '这个文件夹还没有文件。',
                    'Tiada fail dalam folder ini.',
                  )),
                )),
              ])
            : ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: files.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, index) => FileListTile(
                  file: files[index],
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (_) => ProjectFilePreview(file: files[index]),
                  ),
                ),
              ),
      ),
    ]);
  }
}
