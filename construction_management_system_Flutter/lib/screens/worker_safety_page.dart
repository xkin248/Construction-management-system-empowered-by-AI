import 'package:flutter/material.dart';
import '../widgets/app_page_intro.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_button.dart';
import '../widgets/worker_ui.dart';
import 'worker_common_task_page.dart';
import 'worker_toolbox_page.dart';
import 'worker_toolbox_return_page.dart';
import 'worker_toolbox_take_page.dart';

/// Safety tab (reference sheet: bottom bar item 4).
///
/// Three blocks in the order a worker needs them on site:
///  1. today's safety state — how many daily safety jobs are done,
///  2. the jobs themselves (toolbox / housekeeping) plus the tool
///     register (take out, bring back, what is still out).
///
/// Every button that talks to the backend has a loading state and reports
/// success only after the server answers (Button Click UI Spec §2).
class WorkerSafetyPage extends StatefulWidget {
  const WorkerSafetyPage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<WorkerSafetyPage> createState() => _WorkerSafetyPageState();
}

class _WorkerSafetyPageState extends State<WorkerSafetyPage> {
  bool _loading = true;
  Object? _error;
  List<Map<String, dynamic>> _tasks = [];
  int _outstandingTools = 0;
  int? _workerId;
  String _projectName = '';

  @override
  void initState() {
    super.initState();
    AppColors.darkMode.addListener(_rebuild);
    _load();
  }

  @override
  void dispose() {
    AppColors.darkMode.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  bool _isDone(Map<String, dynamic> t) {
    final s = (t['status'] ?? '').toString().toLowerCase();
    return s == 'done' || s == 'completed' || s == 'approved';
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      try {
        final me = await ApiService().me();
        final wid = me['worker_id'];
        _workerId = wid is num
            ? wid.toInt()
            : (me['id'] is num ? (me['id'] as num).toInt() : null);
        if (_workerId != null) {
          final w = await ApiService().getWorker(_workerId!);
          final p = w['project'];
          if (p is Map) {
            _projectName = (p['project_name'] ?? '').toString();
          }
        }
      } catch (_) {
        // identity lookup is best-effort: the checklist still loads
      }

      final preferences = await SharedPreferences.getInstance();
      final selectedProjectId = preferences.getInt('project_id');
      if (selectedProjectId != null) {
        _projectName = '';
        try {
          final projects = await ApiService().getProjects();
          for (final project in projects) {
            if (project is Map && project['project_id'] == selectedProjectId) {
              _projectName = (project['project_name'] ?? '').toString();
              break;
            }
          }
        } catch (_) {
          // The checklist endpoint remains authoritative about project access.
        }
      }
      final r =
          await ApiService().commonTasksToday(projectId: selectedProjectId);
      final raw = r['tasks'];
      final list = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final e in raw) {
          if (e is Map && e['task_kind'] != 'briefing') {
            list.add(Map<String, dynamic>.from(e));
          }
        }
      }

      int outstanding = 0;
      try {
        outstanding = (await ApiService().toolboxOutstanding()).length;
      } catch (_) {
        outstanding = 0;
      }

      if (!mounted) return;
      setState(() {
        _tasks = list;
        _outstandingTools = outstanding;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _openTask(Map<String, dynamic> t) async {
    final id = (t['instance_id'] as num?)?.toInt();
    if (id == null) return;
    final kind = (t['task_kind'] ?? '').toString();
    final done = _isDone(t);
    if (kind == 'toolbox') {
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => WorkerToolboxPage(
          dailyInstanceId: id,
          dailyDone: done,
          projectId: (t['project_id'] as num?)?.toInt(),
        ),
      ));
    } else {
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => WorkerCommonTaskPage(
          instanceId: id,
          projectId: (t['project_id'] as num?)?.toInt(),
          kind: kind,
          initialStatus: (t['status'] ?? 'pending').toString(),
        ),
      ));
    }
    if (!mounted) return;
    await _load();
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    if (!mounted) return;
    await _load();
  }

  // â”€â”€ UI â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  @override
  Widget build(BuildContext context) {
    final body = RefreshIndicator(
      onRefresh: _load,
      color: AppColors.accentSolid,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
        children: [
          AppPageIntro(
            icon: Icons.health_and_safety_rounded,
            enTitle: 'STAY SAFE',
            msTitle: 'KERJA SELAMAT',
            zhTitle: '安全工作',
            enSubtitle: 'Daily safety checks and reports',
            msSubtitle: 'Semakan dan laporan keselamatan',
            zhSubtitle: '每日安全检查与报告',
            worker: true,
          ),
          const SizedBox(height: 14),
          _statusCard(),
          const SizedBox(height: 12),
          _dailyBlock(),
          const SizedBox(height: 12),
          _toolboxBlock(),
        ],
      ),
    );

    if (widget.embedded) return body;

    return Scaffold(
      backgroundColor: AppColors.bgMain,
      appBar: AppBar(
        backgroundColor: AppColors.bgCard,
        elevation: 0,
        surfaceTintColor: AppColors.transparent,
        shape: Border(bottom: BorderSide(color: AppColors.border)),
        iconTheme: IconThemeData(color: AppColors.textPrimary),
        title: Text(
          wT(en: 'SAFETY', ms: 'KESELAMATAN', zh: '安全'),
          style: GoogleFonts.inter(
              fontSize: 17,
              fontWeight: FontWeight.w900,
              color: AppColors.textPrimary),
        ),
      ),
      body: body,
    );
  }

  Widget _card({required Widget child, Color? accent}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.bgCard,
        borderRadius: AppRadius.rXl,
        border: Border.all(color: accent ?? AppColors.border),
        boxShadow: AppShadows.sm,
      ),
      child: child,
    );
  }

  Widget _label(String text) => Text(
        text.toUpperCase(),
        style: GoogleFonts.inter(
            fontSize: 11,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.9,
            color: AppColors.textMuted),
      );

  Widget _statusCard() {
    final total = _tasks.length;
    final done = _tasks.where(_isDone).length;
    final complete = total > 0 && done == total;
    final tint = _error != null
        ? AppColors.danger
        : complete
            ? AppColors.success
            : AppColors.accentSolid;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.bgCard,
        borderRadius: AppRadius.rXl,
        border: Border.all(color: tint.withValues(alpha: 0.35)),
        boxShadow: AppShadows.sm,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.12),
              borderRadius: AppRadius.rMd,
            ),
            child: Icon(
              _error != null
                  ? Icons.gpp_bad_rounded
                  : Icons.health_and_safety_rounded,
              size: 23,
              color: tint,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                _error != null
                    ? wT(
                        en: 'Safety data unavailable',
                        ms: 'Data keselamatan tiada',
                        zh: '安全数据不可用')
                    : complete
                        ? wT(
                            en: "Today's safety is done",
                            ms: 'Keselamatan hari ini selesai',
                            zh: '今日安全项已完成')
                        : wT(
                            en: "Today's safety tasks",
                            ms: 'Tugasan keselamatan hari ini',
                            zh: '今日安全任务'),
                style: GoogleFonts.inter(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    color: AppColors.textPrimary),
              ),
              const SizedBox(height: 2),
              Text(
                _projectName.isEmpty
                    ? wT(en: 'No site assigned', ms: 'Tiada tapak', zh: '未分配工地')
                    : _projectName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    GoogleFonts.inter(fontSize: 12, color: AppColors.textMuted),
              ),
            ]),
          ),
          if (_error == null)
            Text(
              '$done/$total',
              style: GoogleFonts.inter(
                  fontSize: 18, fontWeight: FontWeight.w900, color: tint),
            ),
        ]),
        if (_error == null && total > 0) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : done / total,
              minHeight: 7,
              backgroundColor: AppColors.bgMain,
              valueColor: AlwaysStoppedAnimation<Color>(tint),
            ),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          AppButton(
            label: wT(en: 'Try Again', ms: 'Cuba Lagi', zh: '重试'),
            tone: AppButtonTone.secondary,
            height: 42,
            onPressed: _load,
          ),
        ],
      ]),
    );
  }

  String _kindLabel(String kind) {
    switch (kind) {
      case 'briefing':
        return wT(en: 'Site briefing', ms: 'Taklimat tapak', zh: '工地晨会');
      case 'toolbox':
        return wT(en: 'Toolbox check', ms: 'Semakan kotak alat', zh: '工具箱检查');
      case 'housekeeping':
        return wT(en: 'Housekeeping', ms: 'Kebersihan tapak', zh: '场地清理');
      default:
        return kind.isEmpty
            ? wT(en: 'Safety task', ms: 'Tugasan', zh: '安全任务')
            : kind;
    }
  }

  Widget _dailyBlock() {
    if (_loading) {
      return _card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 22),
          child: Center(
            child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5)),
          ),
        ),
      );
    }
    if (_tasks.isEmpty) {
      return _card(
        child: WEmpty(
          icon: Icons.health_and_safety_outlined,
          title: wT(en: 'NO SAFETY TASKS', ms: 'TIADA TUGASAN', zh: '暂无安全任务'),
          actionLabel: wT(en: 'REFRESH', ms: 'MUAT SEMULA', zh: '刷新'),
          onAction: _load,
        ),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: _label(
            wT(en: 'Daily safety jobs', ms: 'Tugasan harian', zh: '每日安全事项')),
      ),
      for (final t in _tasks) ...[
        _taskRow(t),
        const SizedBox(height: 8),
      ],
    ]);
  }

  Widget _taskRow(Map<String, dynamic> t) {
    final done = _isDone(t);
    final kind = (t['task_kind'] ?? '').toString();
    final tint = done ? AppColors.success : AppColors.accentSolid;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _openTask(t),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: AppColors.bgCard,
          borderRadius: AppRadius.rXl,
          border: Border.all(color: AppColors.border),
          boxShadow: AppShadows.sm,
        ),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              kind == 'toolbox'
                  ? Icons.handyman_rounded
                  : kind == 'housekeeping'
                      ? Icons.cleaning_services_rounded
                      : Icons.groups_rounded,
              size: 19,
              color: tint,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                _kindLabel(kind),
                style: GoogleFonts.inter(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary),
              ),
              const SizedBox(height: 3),
              Row(children: [
                Icon(done ? Icons.verified_rounded : Icons.schedule_rounded,
                    size: 13, color: tint),
                const SizedBox(width: 4),
                Text(
                  done
                      ? wT(en: 'Completed', ms: 'Selesai', zh: '已完成')
                      : wT(en: 'Pending', ms: 'Belum selesai', zh: '待完成'),
                  style: GoogleFonts.inter(
                      fontSize: 11.5, fontWeight: FontWeight.w800, color: tint),
                ),
              ]),
            ]),
          ),
          Icon(Icons.chevron_right_rounded,
              size: 20, color: AppColors.textMuted),
        ]),
      ),
    );
  }

  Widget _toolboxBlock() {
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          _label(wT(en: 'Toolbox register', ms: 'Daftar alat', zh: '工具登记')),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: (_outstandingTools > 0
                      ? AppColors.warning
                      : AppColors.success)
                  .withValues(alpha: 0.12),
              borderRadius: AppRadius.rPill,
            ),
            child: Text(
              wT(
                  en: '$_outstandingTools out',
                  ms: '$_outstandingTools keluar',
                  zh: '未归还 $_outstandingTools'),
              style: GoogleFonts.inter(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                color: _outstandingTools > 0
                    ? AppColors.warning
                    : AppColors.success,
              ),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: AppButton(
              label: wT(en: 'Take Tools', ms: 'Ambil Alat', zh: '取用工具'),
              tone: AppButtonTone.secondary,
              height: 44,
              icon: Icons.outbox_rounded,
              onPressed: () => _open(const WorkerToolboxTakePage()),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: AppButton(
              label: wT(en: 'Return Tools', ms: 'Pulang Alat', zh: '归还工具'),
              tone: AppButtonTone.secondary,
              height: 44,
              icon: Icons.move_to_inbox_rounded,
              onPressed: () => _open(const WorkerToolboxReturnPage()),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Text(
          wT(
            en: 'Every tool out and back needs one photo of the tray.',
            ms: 'Setiap alat keluar dan masuk perlu satu foto dulang.',
            zh: '每次取用与归还都需拍摄一张工具箱照片。',
          ),
          style: GoogleFonts.inter(
              fontSize: 11.5, height: 1.3, color: AppColors.textMuted),
        ),
      ]),
    );
  }
}
