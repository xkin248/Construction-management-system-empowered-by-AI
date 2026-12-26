import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:dio/dio.dart';

import '../constants/trade_levels.dart';
import '../constants/specialties.dart';
import '../l10n/app_strings.dart';
import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../services/project_cache.dart';
import '../theme/app_theme.dart';
import '../utils/date_helper.dart';

/// Manager task form (create + edit).
///
/// Sections follow the Tasks Management reference: basics, requirement (one of
/// the four skill levels + required head count), and schedule (start / due date).
/// Tasks are assigned separately from the task details page.
class TaskForm extends StatefulWidget {
  final Map<String, dynamic>? task;
  final int? initialProjectId;

  const TaskForm({super.key, this.task, this.initialProjectId});

  @override
  State<TaskForm> createState() => _TaskFormState();
}

class _TaskFormState extends State<TaskForm> {
  final _fk = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _desc;

  DateTime? _start;
  DateTime? _due;
  int? _projectId;
  String _priority = 'medium';
  String? _trade;
  String? _requiredSpecialty;

  List _projects = [];
  int _requiredWorkers = 1;
  bool _loadingProjects = true;
  bool _submitting = false;

  bool get _isEdit => widget.task != null;

  @override
  void initState() {
    super.initState();
    final t = widget.task;
    _title = TextEditingController(text: t?['task_name'] ?? '');
    _desc = TextEditingController(text: t?['description'] ?? '');
    _priority = t?['priority'] as String? ?? 'medium';
    _projectId = t?['project_id'] as int? ?? widget.initialProjectId;
    _trade = TradeLevels.normalise(t?['trade'] as String?);
    _requiredSpecialty = t?['required_specialty'] as String?;

    if (t?['due_date'] != null && t!['due_date'].toString().isNotEmpty) {
      _due = DateTime.tryParse(t['due_date'].toString());
    }
    if (t?['started_at'] != null && t!['started_at'].toString().isNotEmpty) {
      _start = DateTime.tryParse(t['started_at'].toString());
    }
    final savedCount = t?['required_workers'];
    if (savedCount is int && savedCount >= 1 && savedCount <= 20) {
      _requiredWorkers = savedCount;
    } else if (t?['assigned_workers'] is List &&
        (t!['assigned_workers'] as List).isNotEmpty) {
      _requiredWorkers = (t['assigned_workers'] as List).length.clamp(1, 20);
    }

    _loadProjects();
  }

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    super.dispose();
  }

  // ──────────────── data ────────────────

  Future<void> _loadProjects() async {
    try {
      _projects = await ProjectCache.get(ApiService(), forceRefresh: true);
      final validIds =
          _projects.map((p) => p['project_id']).whereType<int>().toSet();
      // A modal can outlive a project deletion. Never submit a stale ID.
      if (_projectId != null && !validIds.contains(_projectId)) {
        _projectId = null;
      }
      if (!_isEdit && _projects.isNotEmpty && _projectId == null) {
        _projectId = _projects.first['project_id'];
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() => _loadingProjects = false);
  }

  Future<void> _pickStart() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _start ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: AppSettings.t('Planned start', '计划开始日期', 'Mula dirancang'),
    );
    if (d != null) setState(() => _start = d);
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _due ?? DateTime.now(),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: AppSettings.t('Due date', '截止日期', 'Tarikh akhir'),
    );
    if (d != null) setState(() => _due = d);
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _submit() async {
    if (!(_fk.currentState?.validate() ?? false)) return;
    if (_projectId == null) {
      _say(AppSettings.t(
          'Select a project first', '请先选择项目', 'Pilih projek dahulu'));
      return;
    }
    if (_start != null &&
        _due != null &&
        DateTime(_start!.year, _start!.month, _start!.day)
            .isAfter(DateTime(_due!.year, _due!.month, _due!.day))) {
      _say(AppSettings.t(
        'The start date must be before the due date.',
        '开始日期不能晚于截止日期。',
        'Tarikh mula mesti sebelum tarikh akhir.',
      ));
      return;
    }
    final name = _title.text.trim();
    final desc = _desc.text.trim();
    final vague = _isVagueText(name) || (desc.isNotEmpty && _isVagueText(desc));
    if (_trade == null && vague) {
      final proceed = await _confirmVagueSubmission();
      if (proceed != true || !mounted) return;
    }
    setState(() => _submitting = true);
    try {
      final data = <String, dynamic>{
        'task_name': name,
        'description': desc,
        'project_id': _projectId,
        'priority': _priority,
        'due_date': _due?.toIso8601String().split('T').first,
        'trade': _trade,
        'required_specialty': _requiredSpecialty,
        'required_workers': _requiredWorkers,
        if (!_isEdit && _start != null) 'started_at': _start!.toIso8601String(),
      };
      if (_isEdit) {
        await ApiService().updateTask(widget.task!['task_id'], data);
      } else {
        await ApiService().createTask(data);
      }
      if (mounted) Navigator.pop(context, true);
    } on DioException catch (e) {
      if (mounted) setState(() => _submitting = false);
      _say(e.response?.statusCode == 409
          ? AppSettings.t(
              'The task changed or conflicts with existing assignments. Refresh and try again.',
              '任务已更改或与现有分配冲突，请刷新后重试。',
              'Tugas berubah atau bercanggah dengan tugasan sedia ada. Muat semula dan cuba lagi.')
          : AppSettings.t('Failed to save task. Please try again.',
              '任务保存失败，请重试。', 'Gagal menyimpan tugas. Sila cuba lagi.'));
    } catch (_) {
      if (mounted) setState(() => _submitting = false);
      _say(AppSettings.t('Failed to save task. Please try again.',
          '任务保存失败，请重试。', 'Gagal menyimpan tugas. Sila cuba lagi.'));
    }
  }

  // ──────────────── build ────────────────

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: AppRadius.rMd),
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
          child: Form(
            key: _fk,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(
                        _isEdit
                            ? AppSettings.t(
                                'Edit Task', '编辑任务', 'Sunting Tugas')
                            : AppSettings.t('New Task', '新建任务', 'Tugas Baharu'),
                        style: GoogleFonts.inter(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close,
                          size: 20, color: AppColors.textMuted),
                      tooltip: AppStrings.t('common.cancel'),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  _sectionLabel('BASICS', '基本信息', 'ASAS'),
                  const SizedBox(height: 8),
                  _fieldLabel(AppSettings.t('Task Name', '任务名称', 'Nama Tugas')),
                  const SizedBox(height: 6),
                  TextFormField(
                    controller: _title,
                    validator: (v) =>
                        (v?.trim().isEmpty ?? true) ? 'Required' : null,
                    decoration: _inputDeco(AppSettings.t(
                        'e.g. Foundation Pile Driving',
                        '例如：基础打桩',
                        'cth. Pemancangan Cerucuk')),
                  ),
                  const SizedBox(height: 12),
                  _fieldLabel(
                      AppSettings.t('Description', '任务描述', 'Penerangan')),
                  const SizedBox(height: 6),
                  TextFormField(
                    controller: _desc,
                    maxLines: 2,
                    decoration: _inputDeco(AppSettings.t(
                        'Optional description...',
                        '可选描述...',
                        'Penerangan pilihan...')),
                  ),
                  const SizedBox(height: 16),
                  _sectionLabel('REQUIREMENT', '技能要求', 'KEPERLUAN'),
                  const SizedBox(height: 8),
                  _fieldLabel(AppSettings.t('Project', '项目', 'Projek')),
                  const SizedBox(height: 6),
                  _loadingProjects
                      ? const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: SizedBox(
                              height: 16,
                              width: 16,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                        )
                      : DropdownButtonFormField<int>(
                          initialValue: _projectId,
                          isExpanded: true,
                          decoration: _inputDeco(null),
                          items: _projects
                              .map<DropdownMenuItem<int>>((p) =>
                                  DropdownMenuItem(
                                    value: p['project_id'] as int,
                                    child: Text(p['project_name'] ?? '',
                                        style: GoogleFonts.inter(fontSize: 13)),
                                  ))
                              .toList(),
                          onChanged: _isEdit
                              ? null
                              : (v) {
                                  if (v == _projectId) return;
                                  setState(() => _projectId = v);
                                },
                        ),
                  const SizedBox(height: 14),
                  _fieldLabel(AppSettings.t('Required Skill Level', '所需技能等级',
                      'Tahap Kemahiran Diperlukan')),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _levelChip(null, AppSettings.t('Any', '不限', 'Mana-mana')),
                      ...TradeLevels.all
                          .map((l) => _levelChip(l.value, l.label)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _requiredSpecialty,
                    isExpanded: true,
                    decoration: _inputDeco('Required specialty *'),
                    hint: Text(AppSettings.t(
                        'Select specialty', '选择专业', 'Pilih kepakaran')),
                    items: [
                      const DropdownMenuItem<String>(
                          value: 'none', child: Text('None')),
                      ...Specialties.trades
                          .map((specialty) => DropdownMenuItem<String>(
                                value: specialty,
                                child: Text(Specialties.label(specialty)),
                              )),
                    ],
                    onChanged: (value) =>
                        setState(() => _requiredSpecialty = value),
                    validator: (value) => value == null
                        ? AppSettings.t('Choose a specialty or select None.',
                            '请选择专业或 None。', 'Pilih kepakaran atau Tiada.')
                        : null,
                  ),
                  if (_requiredSpecialty == 'none')
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        AppSettings.t(
                          'AI still checks the title and description for trades. Semi-skilled workers are support; check qualifications for hazardous work.',
                          'AI 仍会根据任务名称和描述识别工种。半熟练工人作为辅助，危险工作前请检查资质。',
                          'AI masih menyemak jenis kerja. Pekerja separa mahir ialah sokongan; semak kelayakan.',
                        ),
                        style: GoogleFonts.inter(
                            fontSize: 12, color: AppColors.textMuted),
                      ),
                    )
                  else if (_requiredSpecialty != null &&
                      (_trade == 'general worker' ||
                          _trade == 'semi skilled worker'))
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        AppSettings.t(
                          'General and semi-skilled workers without a recorded specialty are matched as support; check qualifications.',
                          '没有专业记录的普通或半熟练工人只作为辅助人员匹配；请检查资质。',
                          'Pekerja tanpa kepakaran direkodkan dipadankan sebagai sokongan; semak kelayakan.',
                        ),
                        style: GoogleFonts.inter(
                            fontSize: 12, color: AppColors.textMuted),
                      ),
                    ),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(
                      child: _fieldLabel(AppSettings.t(
                          'Workers Needed', '所需工人数', 'Bilangan Pekerja')),
                    ),
                    _stepper(),
                  ]),
                  const SizedBox(height: 16),
                  _sectionLabel('SCHEDULE', '起止日期', 'JADUAL'),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _fieldLabel(AppSettings.t(
                              'Start Date', '开始日期', 'Tarikh Mula')),
                          const SizedBox(height: 6),
                          _dateButton(_start, _isEdit ? null : _pickStart),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _fieldLabel(AppSettings.t(
                              'Due Date', '截止日期', 'Tarikh Akhir')),
                          const SizedBox(height: 6),
                          _dateButton(_due, _pickDate),
                        ],
                      ),
                    ),
                  ]),
                  const SizedBox(height: 12),
                  Text(
                    AppSettings.t(
                      _isEdit
                          ? 'Start date is read-only to preserve the task history.'
                          : 'The start date is the planned kick-off recorded on the task; the crew still only moves it to In Progress once work actually begins.',
                      _isEdit
                          ? '开始日期只读，以保留任务历史记录。'
                          : '开始日期是记录在任务上的计划开工时间；实际开工仍由现场将任务推进为「进行中」时确认。',
                      _isEdit
                          ? 'Tarikh mula hanya boleh dibaca untuk mengekalkan sejarah tugas.'
                          : 'Tarikh mula ialah permulaan terancang yang direkodkan pada tugas; kerja sebenar tetap ditanda oleh pasukan.',
                    ),
                    style: GoogleFonts.inter(
                        fontSize: 11, color: AppColors.textMuted),
                  ),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _fieldLabel(
                              AppSettings.t('Priority', '优先级', 'Keutamaan')),
                          const SizedBox(height: 6),
                          DropdownButtonFormField<String>(
                            initialValue: _priority,
                            decoration: _inputDeco(null),
                            items: const ['low', 'medium', 'high']
                                .map((p) => DropdownMenuItem(
                                      value: p,
                                      child: Text(
                                          p[0].toUpperCase() + p.substring(1),
                                          style:
                                              GoogleFonts.inter(fontSize: 13)),
                                    ))
                                .toList(),
                            onChanged: (v) => setState(() => _priority = v!),
                          ),
                        ],
                      ),
                    ),
                  ]),
                  const SizedBox(height: 20),
                  Row(children: [
                    Expanded(
                      child: SizedBox(
                        height: 46,
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(context),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: AppColors.border),
                            shape: RoundedRectangleBorder(
                                borderRadius: AppRadius.rMd),
                          ),
                          child: Text(
                            AppSettings.t('Cancel', '取消', 'Batal'),
                            style: GoogleFonts.inter(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textSecondary),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: SizedBox(
                        height: 46,
                        child: ElevatedButton(
                          onPressed: _submitting ? null : _submit,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.accent,
                            foregroundColor: AppColors.accentInk,
                            shape: RoundedRectangleBorder(
                                borderRadius: AppRadius.rMd),
                          ),
                          child: _submitting
                              ? const SizedBox(
                                  height: 18,
                                  width: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: AppColors.accentInk))
                              : Text(
                                  _isEdit
                                      ? AppSettings.t('Save Changes', '保存修改',
                                          'Simpan Perubahan')
                                      : AppSettings.t(
                                          'Create Task', '创建任务', 'Cipta Tugas'),
                                  style: GoogleFonts.inter(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700),
                                ),
                        ),
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _stepper() {
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _stepButton(Icons.remove, _requiredWorkers > 1, () {
        setState(() => _requiredWorkers = _requiredWorkers - 1);
      }),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Text('$_requiredWorkers',
            style: GoogleFonts.inter(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary)),
      ),
      _stepButton(Icons.add, _requiredWorkers < 20, () {
        setState(() => _requiredWorkers = _requiredWorkers + 1);
      }),
    ]);
  }

  Widget _stepButton(IconData icon, bool enabled, VoidCallback onTap) {
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: AppRadius.rMd,
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          borderRadius: AppRadius.rMd,
          border: Border.all(color: AppColors.border),
          color: enabled ? AppColors.bgCard : AppColors.bgMain,
        ),
        child: Icon(icon,
            size: 15,
            color: enabled ? AppColors.textSecondary : AppColors.textMuted),
      ),
    );
  }

  Widget _levelChip(String? value, String label) {
    final active = _trade == value;
    return GestureDetector(
      onTap: () => setState(() => _trade = value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.12)
              : AppColors.bgMain,
          borderRadius: AppRadius.rPill,
          border: Border.all(
              color: active ? AppColors.accent : AppColors.border,
              width: active ? 1.4 : 1),
        ),
        child: Text(
          label,
          style: GoogleFonts.inter(
              fontSize: 12,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? AppColors.accent : AppColors.textSecondary),
        ),
      ),
    );
  }

  Widget _dateButton(DateTime? value, VoidCallback? onTap) {
    return SizedBox(
      height: 46,
      child: OutlinedButton.icon(
        onPressed: onTap,
        icon: const Icon(Icons.calendar_today_outlined, size: 15),
        label: Text(
          value == null
              ? AppSettings.t('Select', '选择', 'Pilih')
              : DateHelper.formatShort(value),
          style: GoogleFonts.inter(fontSize: 13),
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor:
              value == null ? AppColors.textMuted : AppColors.textSecondary,
          side: BorderSide(color: AppColors.border),
          shape: RoundedRectangleBorder(borderRadius: AppRadius.rMd),
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
      ),
    );
  }

  Widget _sectionLabel(String en, String zh, String ms) => Text(
        AppSettings.t(en, zh, ms),
        style: GoogleFonts.inter(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
            color: AppColors.textMuted),
      );

  Widget _fieldLabel(String text) => Text(text,
      style: GoogleFonts.inter(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: AppColors.textSecondary));

  InputDecoration _inputDeco(String? hint) => InputDecoration(
        hintText: hint,
        hintStyle: GoogleFonts.inter(fontSize: 13, color: AppColors.textMuted),
        filled: true,
        fillColor: AppColors.bgMain,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
            borderRadius: AppRadius.rMd,
            borderSide: BorderSide(color: AppColors.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: AppRadius.rMd,
            borderSide: BorderSide(color: AppColors.border)),
        focusedBorder: OutlineInputBorder(
            borderRadius: AppRadius.rMd,
            borderSide: BorderSide(color: AppColors.accent)),
        errorBorder: OutlineInputBorder(
            borderRadius: AppRadius.rMd,
            borderSide: BorderSide(color: AppColors.red)),
      );

  /// Heuristic: placeholder-ish text the AI would fail to interpret
  /// (empty, <3 chars, common junk words, or pure repeated characters).
  bool _isVagueText(String? raw) {
    final s = raw?.trim() ?? '';
    if (s.isEmpty) return true;
    if (s.length < 3) return true;
    final lower = s.toLowerCase();
    const placeholders = {
      'test',
      'abc',
      'xxx',
      'asd',
      '123',
      'todo',
      'testing',
      'testinggg',
      'test1',
      'task',
      'task1',
      'demo',
      'foo',
      'bar',
      'qwerty',
      'lorem',
      'placeholder',
      'n/a',
      'na',
      'none',
    };
    if (placeholders.contains(lower)) return true;
    final runs = lower.runes.toList();
    if (runs.length >= 3 && runs.every((r) => r == runs.first)) return true;
    return false;
  }

  Future<bool?> _confirmVagueSubmission() {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: AppRadius.rLg),
        title: Text(
          AppSettings.t('Task info too vague', '任务信息过于模糊',
              'Maklumat tugas terlalu kabur'),
          style: GoogleFonts.inter(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: Text(
          AppSettings.t(
            'This task name or description looks like a placeholder. Without a clear name or a required skill level, the crew and the AI cannot tell what the work is.',
            '任务名称或描述看起来像占位内容。没有明确名称或技能等级时，工人与 AI 都无法判断这是什么工作。',
            'Nama atau penerangan tugas kelihatan seperti pemegang tempat. Tanpa nama atau tahap kemahiran, pasukan tidak tahu kerja sebenar.',
          ),
          style:
              GoogleFonts.inter(fontSize: 13, color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppSettings.t('Go back', '返回修改', 'Kembali')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppSettings.t('Create anyway', '仍然创建', 'Cipta juga')),
          ),
        ],
      ),
    );
  }
}
