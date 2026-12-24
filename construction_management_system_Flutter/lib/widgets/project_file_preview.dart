import 'package:flutter/material.dart';

import '../models/file.dart';
import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../utils/download_saver.dart';
import 'signed_file_image.dart';

/// Open files only through the existing authenticated, file-scoped link API.
class ProjectFilePreview extends StatefulWidget {
  const ProjectFilePreview({super.key, required this.file});

  final FileItem file;

  @override
  State<ProjectFilePreview> createState() => _ProjectFilePreviewState();
}

class _ProjectFilePreviewState extends State<ProjectFilePreview> {
  bool _opening = false;

  Future<void> _open() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final url = await ApiService().fetchDownloadLink(widget.file.fileId);
      final path = await downloadToTemp(url, widget.file.originalName);
      if (!mounted) return;
      if (path.isEmpty) {
        _message(AppSettings.t(
            'Download started.', '已开始下载。', 'Muat turun bermula.'));
      } else {
        final opened = await openDownloadedFile(path);
        if (!mounted) return;
        if (!opened) {
          _message(AppSettings.t(
            'No suitable app could open this file. Install a compatible viewer and try again.',
            '无法打开此文件，请安装支持此格式的应用后重试。',
            'Tidak dapat membuka fail. Pasang aplikasi yang sesuai dan cuba lagi.',
          ));
        }
      }
    } catch (_) {
      if (mounted) {
        _message(AppSettings.t(
          'Could not open the file. Check your connection or access and try again.',
          '无法打开文件，请检查网络或访问权限后重试。',
          'Tidak dapat membuka fail. Semak sambungan atau akses dan cuba lagi.',
        ));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _message(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    return AlertDialog(
      title: Text(file.originalName),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (file.isImage)
            SizedBox(
              height: 250,
              width: 400,
              child: SignedFileImage(
                fileId: file.fileId,
                fit: BoxFit.contain,
                errorWidget: Center(
                  child: Text(AppSettings.t('Preview unavailable.', '无法预览图片。',
                      'Pratonton tidak tersedia.')),
                ),
              ),
            )
          else
            Text(AppSettings.t(
              'Open or download this document using an app on your device.',
              '下载文件，或使用设备上的应用打开。',
              'Buka atau muat turun dokumen ini menggunakan aplikasi pada peranti anda.',
            )),
          const SizedBox(height: 12),
          Text('${file.fileExtension}  ·  ${file.sizeFormatted}'),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: _opening ? null : () => Navigator.pop(context),
          child: Text(AppSettings.t('Close', '关闭', 'Tutup')),
        ),
        ElevatedButton.icon(
          onPressed: _opening ? null : _open,
          icon: _opening
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.open_in_new),
          label: Text(
              AppSettings.t('Download / Open', '下载 / 打开', 'Muat turun / Buka')),
        ),
      ],
    );
  }
}
