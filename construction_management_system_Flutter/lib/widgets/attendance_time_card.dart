import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/app_settings.dart';
import '../theme/app_theme.dart';

/// Displays the actual attendance settings; editing is committed only on Save.
class AttendanceTimeCard extends StatefulWidget {
  const AttendanceTimeCard(
      {super.key, required this.settings, required this.onSave});

  final Map settings;
  final Future<Map> Function(Map<String, String> values) onSave;

  @override
  State<AttendanceTimeCard> createState() => _AttendanceTimeCardState();
}

class _AttendanceTimeCardState extends State<AttendanceTimeCard> {
  static const _keys = [
    'check_in_start',
    'check_in_end',
    'break_start',
    'break_end',
    'check_out_start',
    'check_out_end',
  ];
  final _controllers = <String, TextEditingController>{};
  late Map<String, String> _saved;
  bool _editing = false;
  bool _saving = false;
  String? _error;

  String _t(String en, String zh, String ms) => AppSettings.t(en, zh, ms);

  @override
  void initState() {
    super.initState();
    _saved = {
      for (final key in _keys) key: (widget.settings[key] ?? '').toString()
    };
    for (final key in _keys) {
      _controllers[key] = TextEditingController(text: _saved[key]);
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  int? _minutes(String? text) {
    final match = RegExp(r'^(\d{2}):(\d{2})$').firstMatch(text?.trim() ?? '');
    if (match == null) return null;
    final hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    if (hour > 23 || minute > 59) return null;
    return hour * 60 + minute;
  }

  Future<void> _save() async {
    final values = {
      for (final key in _keys) key: _controllers[key]!.text.trim()
    };
    if (values.values.any((value) => _minutes(value) == null)) {
      setState(() => _error = _t('Enter times as HH:MM (24-hour).',
          '请输入 24 小时制时间，例如 08:00。', 'Masukkan masa HH:MM (24 jam).'));
      return;
    }
    final times = _keys.map((key) => _minutes(values[key])!).toList();
    for (var i = 1; i < times.length; i++) {
      if (times[i] < times[i - 1] || (i.isOdd && times[i] == times[i - 1])) {
        setState(() => _error = _t(
            'Enter three non-overlapping periods in order.',
            '请按顺序填写三个不重叠的时段，每段结束时间须晚于开始时间。',
            'Masukkan tiga tempoh mengikut urutan tanpa pertindihan.'));
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(values);
      if (!mounted) return;
      setState(() {
        _saved = values;
        _editing = false;
      });
    } catch (_) {
      if (mounted)
        setState(() => _error = _t('Could not save. Please try again.',
            '保存失败，请重试。', 'Tidak dapat menyimpan. Cuba lagi.'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _cancel() {
    for (final key in _keys) {
      _controllers[key]!.text = _saved[key]!;
    }
    setState(() {
      _editing = false;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final groups = [
      (
        _t('Check-in', '上班', 'Daftar masuk'),
        AppColors.green,
        'check_in_start',
        'check_in_end'
      ),
      (_t('Break', '休息', 'Rehat'), AppColors.blue, 'break_start', 'break_end'),
      (
        _t('Check-out', '下班', 'Daftar keluar'),
        AppColors.accent,
        'check_out_start',
        'check_out_end'
      ),
    ];
    return sectionCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
                color: AppColors.greenLight, borderRadius: AppRadius.rMd),
            child:
                Icon(Icons.schedule_rounded, color: AppColors.green, size: 21)),
        const SizedBox(width: 12),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_t('Attendance time', '考勤时间', 'Masa kehadiran'),
              style: GoogleFonts.inter(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary)),
          const SizedBox(height: 3),
          Text(
              _t(
                  'Check-in, break and check-out settings for this project',
                  '当前项目的上下班与休息时间设置',
                  'Tetapan waktu masuk, rehat dan keluar projek ini'),
              style:
                  GoogleFonts.inter(fontSize: 12, color: AppColors.textMuted)),
        ])),
        if (!_editing)
          TextButton.icon(
              onPressed: () => setState(() => _editing = true),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text(_t('Edit', '编辑', 'Sunting')),
              style:
                  TextButton.styleFrom(foregroundColor: AppColors.accentText)),
      ]),
      const SizedBox(height: 20),
      _timeline(groups),
      const SizedBox(height: 14),
      Wrap(spacing: 18, runSpacing: 8, children: [
        for (final group in groups)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.circle, size: 10, color: group.$2),
            const SizedBox(width: 6),
            Text('${group.$1} ${_saved[group.$3]}–${_saved[group.$4]}',
                style: GoogleFonts.inter(
                    fontSize: 12, color: AppColors.textSecondary)),
          ]),
      ]),
      for (final group in groups) ...[
        const SizedBox(height: 20),
        Row(children: [
          Icon(Icons.circle, color: group.$2, size: 13),
          const SizedBox(width: 8),
          Text(group.$1,
              style: GoogleFonts.inter(
                  fontSize: 15, fontWeight: FontWeight.w800, color: group.$2))
        ]),
        const SizedBox(height: 8),
        _timeRow(group.$1, _t('Start', '开始', 'Mula'), group.$3),
        const SizedBox(height: 8),
        _timeRow(group.$1, _t('End', '结束', 'Tamat'), group.$4),
      ],
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(_error!, style: TextStyle(color: AppColors.red)),
      ],
      if (_editing) ...[
        const SizedBox(height: 16),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(
              onPressed: _saving ? null : _cancel,
              child: Text(_t('Cancel', '取消', 'Batal'))),
          const SizedBox(width: 8),
          ElevatedButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving
                  ? _t('Saving…', '保存中…', 'Menyimpan…')
                  : _t('Save', '保存', 'Simpan'))),
        ]),
      ],
    ]));
  }

  Widget _timeRow(String group, String label, String key) => Row(children: [
        Expanded(
            child: Text(label,
                style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary))),
        const SizedBox(width: 12),
        SizedBox(
            width: 100,
            child: Semantics(
                label: '$group $label',
                child: TextField(
                  controller: _controllers[key],
                  readOnly: !_editing,
                  enabled: !_saving,
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.datetime,
                  decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: AppColors.bgMain,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 12),
                      border: OutlineInputBorder(
                          borderRadius: AppRadius.rMd,
                          borderSide: BorderSide(color: AppColors.border)),
                      enabledBorder: OutlineInputBorder(
                          borderRadius: AppRadius.rMd,
                          borderSide: BorderSide(color: AppColors.border))),
                  style: GoogleFonts.inter(
                      fontSize: 16, fontWeight: FontWeight.w700),
                ))),
      ]);

  Widget _timeline(List<(String, Color, String, String)> groups) {
    final boundaries = <int>{0, 1440};
    for (final group in groups) {
      final start = _minutes(_saved[group.$3]);
      final end = _minutes(_saved[group.$4]);
      if (start != null && end != null && start < end) {
        boundaries.addAll([start, end]);
      }
    }
    final points = boundaries.toList()..sort();
    return Column(children: [
      ClipRRect(
          borderRadius: AppRadius.rSm,
          child: SizedBox(
              height: 18,
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (var i = 0; i < points.length - 1; i++)
                  Expanded(
                      flex: points[i + 1] - points[i],
                      child:
                          ColoredBox(color: _segmentColor(points[i], groups))),
              ]))),
      const SizedBox(height: 5),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        for (final label in ['00:00', '06:00', '12:00', '18:00', '24:00'])
          Text(label,
              style:
                  GoogleFonts.inter(fontSize: 10, color: AppColors.textMuted)),
      ]),
    ]);
  }

  Color _segmentColor(
      int minute, List<(String, Color, String, String)> groups) {
    // Break is drawn last so overlapping configured ranges remain legible.
    Color color = AppColors.border;
    for (final group in [groups[0], groups[2], groups[1]]) {
      final start = _minutes(_saved[group.$3]);
      final end = _minutes(_saved[group.$4]);
      if (start != null && end != null && start <= minute && minute < end) {
        color = group.$2;
      }
    }
    return color;
  }
}
