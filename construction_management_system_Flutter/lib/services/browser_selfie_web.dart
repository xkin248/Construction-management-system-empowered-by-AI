// Browser-only live camera capture. No file picker or gallery is used.
// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';

import 'app_settings.dart';

Future<String?> captureBrowserSelfie(BuildContext context) =>
    showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _BrowserSelfieDialog(),
    );

class _BrowserSelfieDialog extends StatefulWidget {
  const _BrowserSelfieDialog();

  @override
  State<_BrowserSelfieDialog> createState() => _BrowserSelfieDialogState();
}

class _BrowserSelfieDialogState extends State<_BrowserSelfieDialog> {
  late final html.VideoElement _video;
  late final String _viewType;
  html.MediaStream? _stream;
  String? _error;
  bool _ready = false;
  static int _nextId = 0;

  @override
  void initState() {
    super.initState();
    _viewType = 'buildsmart-selfie-${_nextId++}';
    _video = html.VideoElement()
      ..autoplay = true
      ..muted = true
      ..setAttribute('playsinline', 'true')
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.objectFit = 'contain';
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (_) => _video);
    _start();
  }

  Future<void> _start() async {
    try {
      final devices = html.window.navigator.mediaDevices;
      if (devices == null) throw StateError('Camera unavailable');
      final stream = await devices.getUserMedia({
        'video': {'facingMode': 'user'},
        'audio': false,
      });
      if (!mounted) {
        for (final track in stream.getTracks()) {
          track.stop();
        }
        return;
      }
      _stream = stream;
      _video.srcObject = stream;
      await _video.play();
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) {
        setState(() => _error = AppSettings.t(
            'Allow camera access in your browser and device settings, then try again.',
            '请在浏览器和设备设置中允许使用相机，然后重试。',
            'Benarkan akses kamera dalam pelayar dan tetapan peranti, kemudian cuba lagi.'));
      }
    }
  }

  void _capture() {
    final width = _video.videoWidth;
    final height = _video.videoHeight;
    if (width == 0 || height == 0) {
      setState(() => _error = AppSettings.t(
          'Camera is still starting. Try again.',
          '相机正在启动，请重试。',
          'Kamera sedang bermula. Cuba lagi.'));
      return;
    }
    final scale = width > height ? 1024 / width : 1024 / height;
    final factor = scale < 1 ? scale : 1.0;
    final canvas = html.CanvasElement(
        width: (width * factor).round(), height: (height * factor).round());
    canvas.context2D
        .drawImageScaled(_video, 0, 0, canvas.width!, canvas.height!);
    final data = canvas.toDataUrl('image/jpeg', 0.7);
    Navigator.of(context).pop(data.substring(data.indexOf(',') + 1));
  }

  @override
  void dispose() {
    _video.srcObject = null;
    for (final track in _stream?.getTracks() ?? <html.MediaStreamTrack>[]) {
      track.stop();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(AppSettings.t(
            'Take a live selfie', '现场自拍', 'Ambil swafoto langsung')),
        content: SizedBox(
          width: 480,
          child: _error != null
              ? Text(_error!)
              : AspectRatio(
                  aspectRatio: 4 / 3,
                  child: Stack(alignment: Alignment.center, children: [
                    HtmlElementView(viewType: _viewType),
                    if (!_ready) const CircularProgressIndicator(),
                  ]),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(AppSettings.t('Cancel', '取消', 'Batal')),
          ),
          FilledButton(
            onPressed: _ready ? _capture : null,
            child: Text(AppSettings.t('Take photo', '拍照', 'Ambil foto')),
          ),
        ],
      );
}
