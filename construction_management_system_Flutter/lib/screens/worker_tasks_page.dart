import 'package:flutter/material.dart';
import '../widgets/app_page_intro.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../theme/app_theme.dart';
import '../widgets/app_scrollbar.dart';
import '../widgets/loading_skeleton.dart';
import '../widgets/w_status_chip.dart';
import '../widgets/worker_ui.dart';
import '../widgets/worker_common_task_card.dart';
import 'worker_task_detail_page.dart';
import 'worker_common_task_page.dart';
import 'worker_toolbox_page.dart';

/// Assigned and daily tasks grouped by the worker's current action.
class WorkerTasksPage extends StatefulWidget {
  const WorkerTasksPage({super.key, this.active = true});

  final bool active;

  @override
  State<WorkerTasksPage> createState() => _WorkerTasksPageState();
}

class _WorkerTasksPageState extends State<WorkerTasksPage> {
  late final ScrollController _scrollCtrl;

  bool _loading = true;
  bool _failed = false;
  bool _dailyFailed = false;
  int _loadGeneration = 0;
  int? _dailyProjectId;
  bool _dailyProjectKnown = false;
  List<Map<String, dynamic>> _dailyTasks = [];
  List<Map<String, dynamic>> _tasks = [];
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _scrollCtrl = ScrollController();
    AppColors.darkMode.addListener(_rebuild);
    AppSettings.lang.addListener(_rebuild);
    if (widget.active) _load();
  }

  @override
  void didUpdateWidget(covariant WorkerTasksPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _load();
  }

  @override
  void dispose() {
    AppColors.darkMode.removeListener(_rebuild);
    AppSettings.lang.removeListener(_rebuild);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    if (mounted) {
      setState(() => _loading = _tasks.isEmpty && _dailyTasks.isEmpty);
    }
    List<Map<String, dynamic>>? tasks;
    List<Map<String, dynamic>>? daily;
    var failed = false;
    var dailyFailed = false;
    await Future.wait([
      () async {
        try {
          final r = await ApiService().workerTaskBoard(refresh: true);
          tasks = ((r['tasks'] ?? []) as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        } catch (_) {
          failed = true;
        }
      }(),
      () async {
        try {
          final prefs = await SharedPreferences.getInstance();
          if (!mounted || generation != _loadGeneration) return;
          final projectId = prefs.getInt('project_id');
          if (mounted &&
              generation == _loadGeneration &&
              _dailyProjectKnown &&
              projectId != _dailyProjectId) {
            setState(() {
              _dailyTasks = [];
              _dailyFailed = false;
            });
          }
          _dailyProjectId = projectId;
          _dailyProjectKnown = true;
          final r = await ApiService().commonTasksToday(projectId: projectId);
          daily = ((r['tasks'] ?? []) as List)
              .whereType<Map>()
              .where((e) => e['task_kind'] != 'briefing')
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        } catch (_) {
          dailyFailed = true;
        }
      }(),
    ]);
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      if (tasks != null) _tasks = tasks!;
      if (daily != null) _dailyTasks = daily!;
      _failed = failed;
      _dailyFailed = dailyFailed;
      _loading = false;
    });
  }

  Future<void> _openDailyTask(Map<String, dynamic> task) async {
    final id = (task['instance_id'] as num?)?.toInt();
    if (id == null) return;
    final kind = (task['task_kind'] ?? '').toString();
    final projectId = (task['project_id'] as num?)?.toInt();
    final status = (task['status'] ?? 'pending').toString();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => kind == 'toolbox'
          ? WorkerToolboxPage(
              dailyInstanceId: id,
              dailyDone: _isCompleted(task),
              projectId: projectId)
          : WorkerCommonTaskPage(
              instanceId: id,
              projectId: projectId,
              kind: kind,
              initialStatus: status),
    ));
    if (mounted) await _load();
  }

  Future<void> _openTask(Map<String, dynamic> task) async {
    final id = task['task_id'] ?? task['id'];
    if (id is! num) {
      toast('NO TASK');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WorkerTaskDetailPage(
        taskId: id.toInt(),
        initial: task,
        onChanged: _load,
      ),
    ));
    if (mounted) await _load();
  }

  // ── bucketing ────────────────────────────────────────────────────────────

  bool _isCompleted(Map<String, dynamic> t) {
    final status = wStatusOf(t['status']);
    return status == WStatus.approved || status == WStatus.submitted;
  }

  bool _isRework(Map<String, dynamic> t) =>
      wStatusOf(t['status']) == WStatus.rejected;

  DateTime? _due(Map<String, dynamic> t) {
    final raw = t['due_date'] ?? t['due'];
    return raw == null ? null : DateTime.tryParse(raw.toString());
  }

  bool _inBucket(Map<String, dynamic> task, int tab) {
    if (_isRework(task)) return tab == 2;
    if (_isCompleted(task)) return tab == 1;
    return tab == 0;
  }

  List<Map<String, dynamic>> _bucket(int tab) {
    final out = _tasks.where((task) => _inBucket(task, tab)).toList();
    out.sort((a, b) {
      final rank = _rank(a).compareTo(_rank(b));
      if (rank != 0) return rank;
      final da = _due(a);
      final db = _due(b);
      if (da != null && db != null) return da.compareTo(db);
      if (da != null) return -1;
      if (db != null) return 1;
      return 0;
    });
    return out;
  }

  List<Map<String, dynamic>> _dailyBucket(int tab) =>
      _dailyTasks.where((task) => _inBucket(task, tab)).toList();

  /// In Progress (0) -> Pending (1) -> Submitted/Approved (2) -> Completed (3).
  int _rank(Map<String, dynamic> t) {
    switch (wStatusOf(t['status'])) {
      case WStatus.inProgress:
        return 0;
      case WStatus.pending:
        return 1;
      case WStatus.rejected:
        return 0;
      case WStatus.submitted:
        return 2;
      case WStatus.approved:
        return _isCompleted(t) ? 3 : 2;
    }
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final visible = _bucket(_tab);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AppPageIntro(
          icon: Icons.checklist_rounded,
          enTitle: 'MY WORK',
          msTitle: 'TUGAS SAYA',
          zhTitle: '我的任务',
          enSubtitle: 'Tap a job to see what to do',
          msSubtitle: 'Tekan tugas untuk lihat arahan',
          zhSubtitle: '点击任务查看工作步骤',
          worker: true,
        ),
        const SizedBox(height: 14),
        _tabs(),
        const SizedBox(height: 12),
        Expanded(child: _body(visible)),
      ]),
    );
  }

  Widget _tabs() {
    final labels = [
      wT(en: 'INCOMPLETE', ms: 'BELUM SIAP', zh: '未完成'),
      wT(en: 'COMPLETE', ms: 'SIAP', zh: '已完成'),
      wT(en: 'REQUEST REWORK', ms: 'KERJA SEMULA', zh: '需要返工'),
    ];
    return Container(
      height: 60,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.bgCard,
        borderRadius: AppRadius.rMd,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(children: [
        for (var i = 0; i < labels.length; i++)
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _tab = i),
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color:
                      _tab == i ? AppColors.accentSolid : AppColors.transparent,
                  borderRadius: AppRadius.rSm,
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '${labels[i]}  ${_bucket(i).length + _dailyBucket(i).length}',
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: _tab == i
                          ? AppColors.onAccent
                          : AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _body(List<Map<String, dynamic>> visible) {
    if (_loading) return const SkeletonList();
    if (_failed && _dailyFailed && _tasks.isEmpty && _dailyTasks.isEmpty) {
      return AppScrollbar(
        controller: _scrollCtrl,
        child: ListView(controller: _scrollCtrl, children: [
          WErrorHint(
            title: wT(en: 'NO SIGNAL', ms: 'TIADA ISYARAT', zh: '无网络'),
            hint: wT(
                en: 'Check internet. Try again.',
                ms: 'Semak internet. Cuba lagi.',
                zh: '请检查网络后重试。'),
            onRetry: _load,
            retryLabel: wT(en: 'RETRY', ms: 'CUBA', zh: '重试'),
          ),
        ]),
      );
    }
    final daily = _dailyBucket(_tab);
    if (visible.isEmpty && daily.isEmpty && !_failed && !_dailyFailed) {
      return AppScrollbar(
        controller: _scrollCtrl,
        child: ListView(controller: _scrollCtrl, children: [
          WEmpty(
            icon: _tab == 1 ? Icons.done_all_rounded : Icons.checklist_rounded,
            title: _tab == 1
                ? wT(
                    en: 'NOTHING FINISHED YET',
                    ms: 'TIADA YANG SIAP',
                    zh: '暂无已完成任务')
                : wT(en: 'NO TASKS', ms: 'TIADA TUGASAN', zh: '暂无任务'),
            actionLabel: wT(en: 'REFRESH', ms: 'MUAT SEMULA', zh: '刷新'),
            actionIcon: Icons.refresh_rounded,
            onAction: _load,
          ),
        ]),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: AppScrollbar(
        controller: _scrollCtrl,
        child: ListView(
          controller: _scrollCtrl,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            if (_failed || _dailyFailed) ...[
              WErrorHint(
                title: wT(
                    en: 'SOME TASKS COULD NOT LOAD',
                    ms: 'SESETENGAH TUGAS GAGAL DIMUAT',
                    zh: '部分任务加载失败'),
                hint: wT(
                    en: 'Check your connection and try again.',
                    ms: 'Semak sambungan dan cuba lagi.',
                    zh: '请检查网络并重试。'),
                onRetry: _load,
              ),
              const SizedBox(height: 10),
            ],
            for (final task in daily) ...[
              WCommonTaskCard(
                kind: (task['task_kind'] ?? '').toString(),
                status: (task['status'] ?? 'pending').toString(),
                done: _isCompleted(task),
                allowDoneTap: task['task_kind'] == 'toolbox',
                onTap: () => _openDailyTask(task),
              ),
              const SizedBox(height: 10),
            ],
            for (final task in visible) ...[
              _TaskCard(task: task, onTap: () => _openTask(task)),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
    );
  }
}

/// One task: name, project, due date and status (icon + word).
class _TaskCard extends StatelessWidget {
  final Map<String, dynamic> task;
  final VoidCallback? onTap;

  const _TaskCard({required this.task, this.onTap});

  DateTime? get _due {
    final raw = task['due_date'] ?? task['due'];
    if (raw == null) return null;
    return DateTime.tryParse(raw.toString());
  }

  String get _dueText {
    final d = _due;
    if (d == null) {
      return wT(en: 'No deadline', ms: 'Tiada tarikh akhir', zh: '无截止时间');
    }
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    return '${d.day} ${months[d.month - 1]}';
  }

  bool get _overdue {
    final d = _due;
    if (d == null) return false;
    if (wIsTerminalStatus(task['status']) ||
        wStatusOf(task['status']) == WStatus.submitted) return false;
    final now = DateTime.now();
    return d.isBefore(DateTime(now.year, now.month, now.day));
  }

  @override
  Widget build(BuildContext context) {
    final name = (task['task_name'] ?? task['name'] ?? '').toString();
    final project = (task['project_name'] ?? '').toString();
    final tint = wStatusTint(wStatusOf(task['status']));

    return Material(
      color: AppColors.bgCard,
      borderRadius: AppRadius.rLg,
      child: InkWell(
        borderRadius: AppRadius.rLg,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 88),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: AppRadius.rLg,
            border: Border.all(color: AppColors.border),
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(
                  name.isEmpty ? wT(en: 'Task', ms: 'Tugasan', zh: '任务') : name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                      color: AppColors.textPrimary),
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded,
                  size: 22, color: AppColors.textMuted),
            ]),
            if (project.isNotEmpty) ...[
              const SizedBox(height: 4),
              Row(children: [
                Icon(Icons.location_city_rounded,
                    size: 16, color: AppColors.textMuted),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    project,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                        fontSize: 13, color: AppColors.textSecondary),
                  ),
                ),
              ]),
            ],
            const SizedBox(height: 8),
            // Wrap keeps status + due date on one line when they fit and drops
            // the date to a second line on narrow screens or large OS font
            // scales, so the row can never overflow its card.
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                WStatusChip(status: task['status'], compact: true),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                    _overdue
                        ? Icons.warning_amber_rounded
                        : Icons.event_rounded,
                    size: 16,
                    color: _overdue ? AppColors.red : AppColors.textMuted,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _dueText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 13,
                      fontWeight: _overdue ? FontWeight.w800 : FontWeight.w500,
                      color: _overdue ? AppColors.red : AppColors.textMuted,
                    ),
                  ),
                ]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration:
                        BoxDecoration(color: tint, shape: BoxShape.circle),
                  ),
                ]),
              ],
            ),
          ]),
        ),
      ),
    );
  }
}
