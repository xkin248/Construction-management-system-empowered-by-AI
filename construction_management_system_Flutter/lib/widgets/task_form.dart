import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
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
import 'auto_assignment_info.dart';

/// Manager task form (create + edit).
///
/// Sections follow the Tasks Management reference: basics, requirement (one of
/// the four skill levels + required head count), schedule (start / due date)
/// and assignment.
///
/// AI selects a matching crew in the form; the manager may adjust it before
/// saving. Nothing is assigned on the server until the task is saved.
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
  List<Map<String, dynamic>> _workers = [];
  final Map<int, String> _todayStatus = {};
  final Set<int> _selectedWorkerIds = {};
  final Map<int, Map> _autoRecommendations = {};
  Map? _autoMatchContext;

  int _requiredWorkers = 1;
  bool _assignmentTouched = false;
  List<Object?>? _autoAssignInputs;

  List<Object?> _currentAutoAssignInputs() => [
        _projectId,
        _trade,
        _requiredSpecialty,
        _title.text.trim(),
        _desc.text.trim(),
        _requiredWorkers,
      ];

  bool _loadingProjects = true;
  bool _loadingWorkers = false;
  bool _workersLoadError = false;
  bool _attendanceLoadError = false;
  bool _attendanceLoading = false;
  int _workersLoadGeneration = 0;
  bool _submitting = false;
  bool _aiBusy = false;
  String? _autoAssignNotice;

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
    final assigned = t?['assigned_workers'];
    if (assigned is List) {
      for (final row in assigned) {
        if (row is Map && row['worker_id'] != null) {
          _selectedWorkerIds.add(row['worker_id'] as int);
        }
      }
    }
    if (_selectedWorkerIds.isEmpty && t?['assigned_worker_id'] is int) {
      _selectedWorkerIds.add(t!['assigned_worker_id'] as int);
    }
    final savedCount = t?['required_workers'];
    if (savedCount is int && savedCount >= 1 && savedCount <= 20) {
      _requiredWorkers = savedCount;
    } else if (_selectedWorkerIds.isNotEmpty) {
      _requiredWorkers = _selectedWorkerIds.length.clamp(1, 20);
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
    await _loadWorkers();
  }

  /// Attendance is informative; an attendance failure must not prevent the
  /// manager from loading workers and requesting a scoped recommendation.
  Future<void> _loadWorkers() async {
    final pid = _projectId;
    if (pid == null) return;
    final generation = ++_workersLoadGeneration;
    setState(() {
      _loadingWorkers = true;
      _workersLoadError = false;
      _attendanceLoadError = false;
      _attendanceLoading = true;
    });
    List workers = [];
    Map attendance = {};
    try {
      workers = await ApiService().getWorkers();
    } catch (_) {
      if (mounted &&
          _projectId == pid &&
          _workersLoadGeneration == generation) {
        setState(() {
          _loadingWorkers = false;
          _workersLoadError = true;
          _attendanceLoading = false;
        });
      }
      return;
    }
    if (!mounted || _projectId != pid || _workersLoadGeneration != generation)
      return;
    setState(() {
      _loadingWorkers = false;
      _workers = workers
          .whereType<Map>()
          .map((w) => Map<String, dynamic>.from(w))
          .toList();
      _todayStatus.clear();
    });
    try {
      attendance = await ApiService().attendanceToday();
    } catch (_) {
      if (mounted &&
          _projectId == pid &&
          _workersLoadGeneration == generation) {
        setState(() {
          _attendanceLoadError = true;
          _attendanceLoading = false;
        });
      }
      return;
    }
    if (!mounted || _projectId != pid || _workersLoadGeneration != generation)
      return;
    final rawRows = (attendance['rows'] ??
        attendance['workers'] ??
        attendance['records'] ??
        []);
    setState(() {
      _attendanceLoading = false;
      if (rawRows is! List) {
        _attendanceLoadError = true;
        return;
      }
      final rows = rawRows;
      for (final r in rows) {
        if (r is Map && r['worker_id'] is int) {
          _todayStatus[r['worker_id'] as int] =
              (r['today_status'] ?? r['status'] ?? '').toString();
        }
      }
    });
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

  void _sayAuto(String message) {
    if (mounted) setState(() => _autoAssignNotice = message);
  }

  // ──────────────── AI auto-assign (suggest, then confirm) ────────────────

  Future<void> _openAiSuggest() async {
    if (_selectedWorkerIds.isNotEmpty) {
      _sayAuto(AppSettings.t(
          'Workers are already selected. Clear them first to use auto-assign.',
          '已选择工人，请先清除选择再自动分配。',
          'Pekerja sudah dipilih. Kosongkan pilihan dahulu.'));
      return;
    }
    final pid = _projectId;
    if (pid == null) {
      _sayAuto(AppSettings.t(
          'Select a project first', '请先选择项目', 'Pilih projek dahulu'));
      return;
    }
    final title = _title.text.trim();
    final desc = _desc.text.trim();
    final level = _trade;
    final specialty = _requiredSpecialty;
    final needed = _requiredWorkers;
    if (title.isEmpty) {
      _sayAuto(AppSettings.t('Enter a task title first.', '请先输入任务名称。',
          'Masukkan tajuk tugas dahulu.'));
      return;
    }
    if (specialty == null) {
      _sayAuto(AppSettings.t('Choose a specialty or select None first.',
          '请先选择专业，或选择 None。', 'Pilih kepakaran atau Tiada dahulu.'));
      return;
    }
    setState(() {
      _aiBusy = true;
      _autoAssignNotice = null;
    });
    Map preview = {};
    try {
      preview = await ApiService().aiTaskMatchPreview(level ?? 'any', pid,
          requiredWorkers: needed,
          requiredSpecialty: specialty,
          taskName: title,
          description: desc,
          taskId: widget.task?['task_id'] as int?);
    } on DioException catch (e) {
      if (mounted) setState(() => _aiBusy = false);
      final status = e.response?.statusCode;
      final data = e.response?.data;
      final detail =
          data is Map ? (data['detail'] ?? '').toString().toLowerCase() : '';
      _sayAuto(status == 404
          ? AppSettings.t('No workers found in the Attendance roster.',
              'Attendance 名单里没有工人。', 'Tiada pekerja dalam senarai kehadiran.')
          : status == 422
              ? detail.contains('multiple specialties')
                  ? AppSettings.t(
                      'The task mentions multiple trades. Select the required specialty or split the work into separate tasks.',
                      '任务包含多个工种。请选择所需专业，或把工作分成不同任务。',
                      'Tugas melibatkan beberapa bidang. Pilih kepakaran atau asingkan tugas.')
                  : detail.contains('not in the specialty list')
                      ? AppSettings.t(
                          'A trade in the task is not in the Specialty list. Select a specialty or assign manually.',
                          '任务中的工种不在专业列表里。请选择专业或手动分配。',
                          'Bidang tugas tiada dalam senarai. Pilih kepakaran atau tugaskan secara manual.')
                      : AppSettings.t(
                          'Check the task title, description and specialty; they may be unclear or conflict.',
                          '请检查任务名称、描述和专业，内容可能不明确或互相冲突。',
                          'Semak tajuk, penerangan dan kepakaran tugas.')
              : AppSettings.t(
                  'AI suggestions are unavailable right now — pick workers manually.',
                  '暂时无法获取 AI 推荐，请手动选择工人。',
                  'Cadangan AI tidak tersedia sekarang — pilih pekerja secara manual.',
                ));
      return;
    } catch (_) {
      if (mounted) setState(() => _aiBusy = false);
      _sayAuto(AppSettings.t('AI suggestions are unavailable right now.',
          '暂时无法获取推荐。', 'Cadangan tidak tersedia.'));
      return;
    }
    if (!mounted) return;
    setState(() => _aiBusy = false);

    if (_projectId != pid ||
        _trade != level ||
        _requiredSpecialty != specialty ||
        _title.text.trim() != title ||
        _desc.text.trim() != desc ||
        _requiredWorkers != needed ||
        _selectedWorkerIds.isNotEmpty) {
      _sayAuto(AppSettings.t(
          'Task details changed. Please run auto-assign again.',
          '任务资料已更改，请重新自动分配。',
          'Butiran berubah. Sila cuba lagi.'));
      return;
    }
    final raw = (preview['workers'] as List?) ?? const [];
    final chosen = raw
        .whereType<Map>()
        .map((row) => row['worker_id'])
        .whereType<int>()
        .toSet()
        .take(needed)
        .toSet();
    if (chosen.length < needed) {
      _sayAuto(autoAssignmentShortage(preview));
      return;
    }
    setState(() {
      _selectedWorkerIds
        ..clear()
        ..addAll(chosen);
      _autoRecommendations
        ..clear()
        ..addEntries(raw
            .whereType<Map>()
            .where((row) => chosen.contains(row['worker_id']))
            .map((row) => MapEntry(row['worker_id'] as int, row)));
      _autoMatchContext = preview;
      _autoAssignInputs = _currentAutoAssignInputs();
      _assignmentTouched = true;
    });
    _sayAuto(AppSettings.t(
      'Recommendation applied — adjust the list if needed, then create the task.',
      '已套用推荐，可继续人工调整后再创建任务。',
      'Cadangan digunakan — laraskan jika perlu, kemudian cipta tugas.',
    ));
  }

  // ──────────────── labels ────────────────

  /// Whitelisted level label only. A dirty stored trade (e.g. "426788") must
  /// never reach the screen, so it collapses to an em dash — same rule as the
  /// worker side.
  String _levelLabel(String? raw) => TradeLevels.strict(raw) ?? '—';

  String _availabilityLabel(String? status) {
    if (_attendanceLoading) {
      return AppSettings.t(
          'Checking attendance', '正在查询考勤', 'Menyemak kehadiran');
    }
    if (_attendanceLoadError) {
      return AppSettings.t(
          'Attendance unavailable', '考勤资料不可用', 'Kehadiran tidak tersedia');
    }
    switch ((status ?? '').toLowerCase()) {
      case 'present':
      case 'checked_in':
      case 'on_site':
      case 'on time':
        return AppSettings.t('On site today', '今日在场', 'Hadir hari ini');
      case 'late':
        return AppSettings.t('Checked in late', '今日迟到', 'Daftar lewat');
      default:
        return AppSettings.t('Not checked in', '未签到', 'Belum daftar masuk');
    }
  }

  Color _availabilityColor(String? status) {
    switch ((status ?? '').toLowerCase()) {
      case 'present':
      case 'checked_in':
      case 'on_site':
      case 'on time':
        return AppColors.green;
      case 'late':
        return AppColors.yellow;
      default:
        return AppColors.textMuted;
    }
  }

  // ──────────────── submit ────────────────

  Future<void> _submit() async {
    if (!(_fk.currentState?.validate() ?? false)) return;
    if (_autoAssignInputs != null &&
        !listEquals(_autoAssignInputs, _currentAutoAssignInputs())) {
      _say(AppSettings.t(
          'Task requirements changed. Clear the selected workers and run auto-assign again.',
          '任务要求已更改，请清除已选工人并重新自动分配。',
          'Keperluan berubah. Kosongkan pekerja dan jalankan auto-tugasan semula.'));
      return;
    }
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
        if (_autoAssignInputs != null) 'auto_assignment': true,
        if (!_isEdit && _start != null) 'started_at': _start!.toIso8601String(),
      };
      // Send the assignment only when it is meaningful: on create always, on
      // edit only after the manager touched the list — otherwise an empty
      // selection (e.g. workers failed to load) would wipe the existing crew.
      if (!_isEdit || _assignmentTouched) {
        data['worker_ids'] = _selectedWorkerIds.toList();
      }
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
              'Worker assignments or qualifications changed. Clear the selection and try again.',
              '工人分配或技能已更改，请清除选择后重试。',
              'Tugasan atau kelayakan pekerja berubah. Kosongkan pilihan dan cuba lagi.')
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
                                  setState(() {
                                    _projectId = v;
                                    _workers = [];
                                    _todayStatus.clear();
                                    _selectedWorkerIds.clear();
                                    _autoRecommendations.clear();
                                    _autoAssignInputs = null;
                                    _assignmentTouched = true;
                                  });
                                  _loadWorkers();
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
                  const SizedBox(height: 16),
                  _assignmentSection(),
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

  // ──────────────── assignment section ────────────────

  Widget _assignmentSection() {
    final needed = _requiredWorkers;
    final chosen = _selectedWorkerIds.length;
    final ready = chosen >= needed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(child: _sectionLabel('ASSIGNMENT', '指派工人', 'PENUGASAN')),
          OutlinedButton.icon(
            onPressed: _aiBusy || _loadingWorkers || _workersLoadError
                ? null
                : _openAiSuggest,
            icon: _aiBusy
                ? const SizedBox(
                    height: 14,
                    width: 14,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.auto_awesome, size: 15),
            label: Text(
              AppSettings.t('AI Auto-Assign', 'AI 自动分配', 'Auto Tugasan AI'),
              style:
                  GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.accent,
              side: BorderSide(color: AppColors.accent.withValues(alpha: 0.5)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              shape: RoundedRectangleBorder(borderRadius: AppRadius.rPill),
            ),
          ),
        ]),
        if (_autoAssignNotice != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(_autoAssignNotice!,
                  style: GoogleFonts.inter(
                      fontSize: 12, color: AppColors.textPrimary)),
            ),
          ),
        if ((_attendanceLoadError || _attendanceLoading) &&
            !_loadingWorkers &&
            !_workersLoadError)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
                AppSettings.t(
                  'Attendance is unavailable or loading; check worker availability before assigning.',
                  '考勤资料未加载，请分配前确认工人的可用情况。',
                  'Kehadiran belum tersedia; semak ketersediaan pekerja sebelum menugaskan.',
                ),
                style: GoogleFonts.inter(
                    fontSize: 12, color: AppColors.textMuted)),
          ),
        const SizedBox(height: 6),
        Row(children: [
          Text(
            '${AppSettings.t('Selected', '已选', 'Dipilih')} $chosen / $needed',
            style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: ready ? AppColors.green : AppColors.textMuted),
          ),
          const Spacer(),
          if (_selectedWorkerIds.isNotEmpty &&
              !_loadingWorkers &&
              !_workersLoadError)
            TextButton(
              onPressed: () => setState(() {
                _selectedWorkerIds.clear();
                _autoRecommendations.clear();
                _autoAssignInputs = null;
                _assignmentTouched = true;
              }),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                _autoRecommendations.isNotEmpty
                    ? AppSettings.t(
                        'Undo recommendation', '撤销推荐', 'Buat asal cadangan')
                    : AppSettings.t('Clear all', '全部清除', 'Kosongkan'),
                style:
                    GoogleFonts.inter(fontSize: 12, color: AppColors.textMuted),
              ),
            ),
        ]),
        const SizedBox(height: 6),
        if (_autoRecommendations.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.bgCard,
                borderRadius: AppRadius.rMd,
                border: Border.all(color: AppColors.border)),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  AppSettings.t(
                      'Recommended workers', '推荐工人', 'Pekerja dicadangkan'),
                  style: GoogleFonts.inter(
                      fontWeight: FontWeight.w700, fontSize: 12)),
              if (_autoMatchContext != null &&
                  autoAssignmentSpecialty(_autoMatchContext!) != null)
                Text(autoAssignmentSpecialty(_autoMatchContext!)!,
                    style: GoogleFonts.inter(
                        fontSize: 11, color: AppColors.textSecondary)),
              ..._autoRecommendations.values.map((worker) => Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              '${worker['worker_name'] ?? worker['name'] ?? '-'} · ${worker['trade'] ?? '-'}',
                              style: GoogleFonts.inter(
                                  fontWeight: FontWeight.w600, fontSize: 12)),
                          Text(autoAssignmentReason(worker),
                              style: GoogleFonts.inter(fontSize: 11)),
                          Text(autoAssignmentWorkload(worker),
                              style: GoogleFonts.inter(
                                  fontSize: 11, color: AppColors.textMuted)),
                        ]),
                  )),
            ]),
          ),
        if (_loadingWorkers)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(
                child: SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))),
          )
        else if (_workersLoadError)
          TextButton.icon(
            onPressed: _loadWorkers,
            icon: const Icon(Icons.refresh),
            label: Text(AppSettings.t('Could not load workers. Tap to retry.',
                '无法加载工人，请点击重试。', 'Tidak dapat memuatkan pekerja. Cuba lagi.')),
          )
        else if (_workers.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.bgMain,
              borderRadius: AppRadius.rMd,
              border: Border.all(color: AppColors.border),
            ),
            child: Text(
              AppSettings.t(
                'No workers in the Attendance roster yet. Create the task now and assign the crew later.',
                'Attendance 名单暂无工人。可先创建任务，之后再指派工人。',
                'Tiada pekerja dalam projek ini. Cipta tugas dahulu dan tugaskan kemudian.',
              ),
              style:
                  GoogleFonts.inter(fontSize: 12, color: AppColors.textMuted),
            ),
          )
        else
          Container(
            constraints: const BoxConstraints(maxHeight: 216),
            decoration: BoxDecoration(
              color: AppColors.bgMain,
              borderRadius: AppRadius.rMd,
              border: Border.all(color: AppColors.border),
            ),
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: _workers.length,
              separatorBuilder: (_, __) => Divider(
                  height: 1, color: AppColors.border.withValues(alpha: 0.5)),
              itemBuilder: (_, i) => _workerRow(_workers[i]),
            ),
          ),
        const SizedBox(height: 6),
        Text(
          AppSettings.t(
            'AI only recommends — the crew is assigned when you press Create Task, and you can change anyone on the list first.',
            'AI 只做推荐：按「创建任务」后才正式派工，可先任意修改名单。',
            'AI hanya mencadangkan — pasukan ditugaskan selepas anda tekan Cipta Tugas.',
          ),
          style: GoogleFonts.inter(fontSize: 11, color: AppColors.textMuted),
        ),
      ],
    );
  }

  Widget _workerRow(Map<String, dynamic> w) {
    final id = w['worker_id'] as int?;
    if (id == null) return const SizedBox.shrink();
    final selected = _selectedWorkerIds.contains(id);
    final status = _todayStatus[id];
    return InkWell(
      onTap: () => setState(() {
        _assignmentTouched = true;
        _autoAssignInputs = null;
        _autoRecommendations.clear();
        if (selected) {
          _selectedWorkerIds.remove(id);
        } else {
          _selectedWorkerIds.add(id);
        }
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(children: [
          Icon(
            selected
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded,
            size: 18,
            color: selected ? AppColors.accent : AppColors.textMuted,
          ),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                (w['name'] ?? w['worker_name'] ?? '-').toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary),
              ),
              const SizedBox(height: 2),
              Row(children: [
                Icon(Icons.engineering_outlined,
                    size: 11, color: AppColors.textMuted),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    _levelLabel(w['trade'] as String?),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                        fontSize: 11, color: AppColors.textMuted),
                  ),
                ),
              ]),
              if (_autoRecommendations[id] case final recommendation?) ...[
                const SizedBox(height: 3),
                Text(autoAssignmentReason(recommendation),
                    style: GoogleFonts.inter(
                        fontSize: 11, color: AppColors.textSecondary)),
                Text(autoAssignmentWorkload(recommendation),
                    style: GoogleFonts.inter(
                        fontSize: 11, color: AppColors.textMuted)),
              ],
            ]),
          ),
          const SizedBox(width: 8),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                  color: _availabilityColor(status), shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
            Text(
              _availabilityLabel(status),
              style:
                  GoogleFonts.inter(fontSize: 10, color: AppColors.textMuted),
            ),
          ]),
        ]),
      ),
    );
  }

  // ──────────────── small pieces ────────────────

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
