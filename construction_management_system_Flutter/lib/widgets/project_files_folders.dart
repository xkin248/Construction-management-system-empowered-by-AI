import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../models/file.dart';
import '../services/app_settings.dart';
import '../theme/app_theme.dart';
import 'file_tiles.dart';

/// The project detail's Files tab shows one category at a time, including
/// empty categories. File rows have already been scoped to this project.
class ProjectFilesFolders extends StatefulWidget {
  const ProjectFilesFolders({super.key, required this.files});

  final List<FileItem> files;

  @override
  State<ProjectFilesFolders> createState() => _ProjectFilesFoldersState();
}

class _ProjectFilesFoldersState extends State<ProjectFilesFolders> {
  String _category = kFileCategories.first;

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
                itemBuilder: (_, index) => FileListTile(file: files[index]),
              ),
      ),
    ]);
  }
}
