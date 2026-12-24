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
        'Delete "$name" and its tasks, attendance, files and photos? Worker accounts will be kept.',
        '删除“$name”及其任务、考勤、文件和照片？工人账号会保留。',
        'Padam "$name" serta tugas, kehadiran, fail dan foto? Akaun pekerja akan dikekalkan.',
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
            'This permanently deletes "$name" and its records. Stored files and photos are cleaned up in the background. This cannot be undone.',
            '这会永久删除“$name”及其记录，文件和照片将在后台清理，无法撤销。',
            'Ini memadam "$name" dan rekodnya secara kekal. Fail dan foto dibersihkan di latar belakang. Tindakan ini tidak boleh dibatalkan.',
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
