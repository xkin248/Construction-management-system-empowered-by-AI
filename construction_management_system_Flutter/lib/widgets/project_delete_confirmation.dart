import 'package:flutter/material.dart';

import '../services/app_settings.dart';
import '../theme/app_theme.dart';

/// Two explicit confirmations; dismissing either dialog always cancels.
Future<bool> confirmProjectDeletion(BuildContext context, String name) async {
  final first = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(AppSettings.t('Delete project?', '删除项目？', 'Padam projek?')),
      content: Text(AppSettings.t(
        'Do you want to delete "$name"? Projects with associated records cannot be deleted.',
        '确定要删除“$name”吗？有关联资料的项目不能删除。',
        'Padam "$name"? Projek yang mempunyai rekod berkaitan tidak boleh dipadam.',
      )),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AppSettings.t('Cancel', '取消', 'Batal'))),
        TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AppSettings.t('Continue', '继续', 'Teruskan'))),
      ],
    ),
  );
  if (first != true || !context.mounted) return false;
  return await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
              AppSettings.t('Confirm deletion', '再次确认删除', 'Sahkan pemadaman')),
          content: Text(AppSettings.t(
            'This permanently deletes "$name". This action cannot be undone. Delete it now?',
            '这会永久删除“$name”，无法撤销。确定现在删除吗？',
            'Ini memadam "$name" secara kekal dan tidak boleh dibatalkan. Padam sekarang?',
          )),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(AppSettings.t('Cancel', '取消', 'Batal'))),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: TextButton.styleFrom(foregroundColor: AppColors.red),
              child: Text(AppSettings.t(
                  'Delete permanently', '永久删除', 'Padam secara kekal')),
            ),
          ],
        ),
      ) ==
      true;
}
