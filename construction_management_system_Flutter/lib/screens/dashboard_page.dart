import 'package:flutter/material.dart';
import 'dart:async';

import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../services/project_cache.dart';
import '../services/project_scope.dart';
import '../l10n/app_strings.dart';
import '../widgets/loading_skeleton.dart';
import '../widgets/failure_state.dart';
import '../widgets/add_worker_sheet.dart';
import '../widgets/task_form.dart';
import 'notifications_page.dart';
import '../widgets/dashboard/dashboard_chart_cards.dart';
import '../widgets/dashboard/dashboard_kpi_cards.dart';
import '../widgets/dashboard/dashboard_live_cards.dart';
import 'projects_page.dart';
import '../widgets/dashboard/dashboard_project_cards.dart';
import '../widgets/dashboard/dashboard_quick_actions.dart';
import '../widgets/dashboard/dashboard_section_parts.dart';
import '../widgets/dashboard/dashboard_welcome_card.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  bool ld = true;
  String? _loadError;
  Map kpi = {};
  Map attSummary = {};
  List projects = [];
  List<Map> _weeklyAtt = [];
  Timer? _autoRefreshTimer;
  int _loadVersion = 0;

  // Signed-in user profile (only used for the personalised welcome line).
  Map _me = {};

  // ── Live blocks (spec PART B3) ───────────────────────────────────────────
  /// Project scope of the live blocks; null = every project.
  int? _dashPid;

  // Keep the manager landing page focused on live operational numbers.
  // Deeper reporting remains available from its dedicated navigation pages.
  // Keep the full operational view visible: the compact feed was useful for
  // early validation, but it hid charts, safety alerts and crew activity from
  // the manager's landing screen.
  bool get _showRealtimeOnly => false;

  @override
  void initState() {
    super.initState();
    _dashPid = ProjectScope.activeProjectId.value;
    AppColors.darkMode.addListener(_rebuild);
    AppSettings.lang.addListener(_rebuild);
    ProjectScope.activeProjectId.addListener(_onProjectScopeChanged);
    _load();
    _loadProfile();
    _startAutoRefresh();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _onProjectScopeChanged() {
    _dashPid = ProjectScope.activeProjectId.value;
    attSummary = {};
    _load();
  }

  Future<void> _loadProfile() async {
    try {
      final me = await ApiService().me();
      if (mounted) setState(() => _me = me);
    } catch (_) {
      // The welcome card can still render without profile details.
    }
  }

  void _startAutoRefresh() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer =
        Timer.periodic(const Duration(seconds: 60), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    AppColors.darkMode.removeListener(_rebuild);
    AppSettings.lang.removeListener(_rebuild);
    ProjectScope.activeProjectId.removeListener(_onProjectScopeChanged);
    _autoRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false, bool forceRefresh = false}) async {
    if (!silent) setState(() => ld = true);
    final version = ++_loadVersion;
    final scope = ProjectScope.activeProjectId.value;
    final errs = <String>[];

    Future<void> safe(
        String tag, Future<dynamic> f, void Function(dynamic) assign) async {
      try {
        final value = await f;
        if (mounted && version == _loadVersion) assign(value);
      } catch (e) {
        errs.add('$tag: $e');
      }
    }

    // Load each section independently so a single failed endpoint (500/timeout)
    // never blanks out the whole dashboard on mobile.
    await Future.wait([
      safe('kpi', ApiService().kpi(), (v) => kpi = v as Map),
      safe('attendance', ApiService().attendanceToday(pid: scope), (v) {
        if (scope == ProjectScope.activeProjectId.value) attSummary = v as Map;
      }),
      safe('projects', ProjectCache.get(ApiService()),
          (v) => projects = v as List),
      safe('weekly', ApiService().getWeeklyAttendanceStats(), (v) {
        final weekly = v as Map;
        _weeklyAtt = List<Map>.from(weekly['days'] ?? []);
      }),
    ]);

    if (mounted && version == _loadVersion) {
      setState(() {
        ld = false;
        _loadError = errs.isEmpty ? null : errs.join('\n');
      });
      if (errs.isNotEmpty && !silent) {
        toast('Some dashboard data failed to load: ${errs.first}');
      }
    }
  }

  @override
  Widget build(BuildContext c) {
    if (ld) {
      return Container(
        color: AppColors.bgMain,
        child: LayoutBuilder(
          builder: (context, constraints) => SkeletonDashboard(
            padding: EdgeInsets.all(constraints.maxWidth < 600 ? 16 : 24),
          ),
        ),
      );
    }

    // First paint failed for every endpoint: one actionable failure state
    // (icon + reason + retry) instead of an empty dashboard full of zeros.
    if (_loadError != null && kpi.isEmpty && projects.isEmpty) {
      return Container(
        color: AppColors.bgMain,
        child: FailureState(error: _loadError, onRetry: () => _load()),
      );
    }

    final totalWorkers =
        attSummary['total'] ?? (_dashPid == null ? kpi['total_workers'] : null);
    // Total projects for the KPI grid: backend value when present, otherwise the
    // locally loaded project list (never null, so the card cannot crash).
    final int totalProjects = (kpi['total_projects'] is num)
        ? (kpi['total_projects'] as num).toInt()
        : projects.length;
    final present = (attSummary['present'] ?? 0) as int;
    final late = (attSummary['late'] ?? 0) as int;
    final onSite =
        attSummary.isNotEmpty ? present + late : (kpi['today_attendance'] ?? 0);
    final totalAtt = (attSummary['total'] as num?)?.toInt() ??
        (totalWorkers as num?)?.toInt() ??
        0;
    final todayRate =
        totalAtt > 0 ? ((present + late) / totalAtt * 100).round() : 0;

    if (_showRealtimeOnly) {
      return _realtimeDashboardView(
        attendanceRate: todayRate,
        siteProgress: _averageSiteProgress(),
        totalProjects: totalProjects,
        tasksInProgress: (kpi['in_progress_tasks'] as num?)?.toInt() ?? 0,
      );
    }

    // Weekly attendance data from backend (Mon-Sun, daily attendance count of the current week)
    final weeklyData = _weeklyAtt
        .map((d) => ((d['present_workers'] ?? d['check_in_count'] ?? 0) as num)
            .toDouble())
        .toList();
    final weekLabels = _weeklyAtt.map((d) {
      final wd = ((d['weekday'] as num?) ?? 0).toInt();
      const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return names[wd.clamp(0, 6).toInt()];
    }).toList();

    // Task distribution from KPI
    final completed = (kpi['completed_tasks'] ?? 0) as int;
    final inProgress = (kpi['in_progress_tasks'] ?? 0) as int;
    final pending = (kpi['pending_tasks'] ?? 0) as int;
    final totalTasks = completed + inProgress + pending;
    final completedPct =
        totalTasks > 0 ? (completed / totalTasks * 100).toInt() : 0;
    final inProgressPct =
        totalTasks > 0 ? (inProgress / totalTasks * 100).toInt() : 0;
    final pendingPct =
        totalTasks > 0 ? (pending / totalTasks * 100).toInt() : 0;
    final upcoming = _upcomingProjects();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isPhone = constraints.maxWidth < 600;
        final hPad = isPhone ? 16.0 : 24.0;
        final vPad = isPhone ? 16.0 : 24.0;
        return RefreshIndicator(
          onRefresh: () => _load(forceRefresh: true),
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: hPad, vertical: vPad),
            children: [
              // ── Load error banner with retry ──
              if (_loadError != null) ...[
                DashboardErrorBanner(
                  message:
                      AppStrings.t(failureKindOf(_loadError).descriptionKey),
                  onRetry: () => _load(forceRefresh: true),
                ),
                const SizedBox(height: 16),
              ],
              // ── 0. Greeting / date / project scope / notification bell ──
              RepaintBoundary(child: _dashTopBar(isPhone)),
              const SizedBox(height: 12),

              // ── 1. Welcome greeting (who you are + what this page does) ──
              WelcomeCard(me: _me),
              const SizedBox(height: 12),

              // ── 1b. KPI grid — four cards, 2 columns on phone / 4 on desktop ──
              RepaintBoundary(
                child: _kpiGrid(
                  isPhone: isPhone,
                  totalProjects: totalProjects,
                  inProgress: inProgress,
                  pending: pending,
                  totalWorkers: (totalWorkers as num?)?.toInt(),
                  onSite: onSite is int ? onSite : 0,
                  todayRate: todayRate,
                  present: present,
                  totalAtt: totalAtt,
                ),
              ),
              const SizedBox(height: 16),

              // ── 3b. Project status ──
              RepaintBoundary(
                child: _projectStatusCard(),
              ),
              const SizedBox(height: 20),

              // ── 3. Quick actions — the 3 things a new user does most ──
              QuickActionsCard(
                  onNewTask: _quickNewTask,
                  onAddWorker: _quickAddWorker,
                  onNotifications: _quickNotifications),
              const SizedBox(height: 20),

              // ── 4. Charts / trends — collapsed, opened on demand ──
              CollapsibleSection(
                icon: Icons.insights_rounded,
                title: AppStrings.t('dash.insightsTitle'),
                subtitle: AppStrings.t('dash.insightsSub'),
                children: [
                  LayoutBuilder(builder: (ctx, cs) {
                    final isWide = cs.maxWidth > 600;
                    if (isWide) {
                      return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                                flex: 3,
                                child: RepaintBoundary(
                                    child: WeeklyAttendanceCard(
                                        data: weeklyData, labels: weekLabels))),
                            const SizedBox(width: 16),
                            SizedBox(
                                width: 240,
                                child: RepaintBoundary(
                                    child: TaskDistributionCard(
                                        completedPct: completedPct,
                                        inProgressPct: inProgressPct,
                                        pendingPct: pendingPct,
                                        hasTasks: totalTasks > 0))),
                          ]);
                    }
                    return Column(children: [
                      RepaintBoundary(
                          child: WeeklyAttendanceCard(
                              data: weeklyData, labels: weekLabels)),
                      const SizedBox(height: 16),
                      RepaintBoundary(
                          child: TaskDistributionCard(
                              completedPct: completedPct,
                              inProgressPct: inProgressPct,
                              pendingPct: pendingPct,
                              hasTasks: totalTasks > 0)),
                    ]);
                  }),
                  const SizedBox(height: 20),
                  SectionHeader('Upcoming Due Projects',
                      sub: 'Projects due within 30 days or overdue'),
                  const SizedBox(height: 12),
                  if (upcoming.isEmpty)
                    DashboardEmptyBox(AppStrings.t('dash.noDueProjects'),
                        icon: Icons.event_note_outlined)
                  else
                    ...upcoming.map((p) => UpcomingProjectCard(project: p)),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _quickNewTask() async {
    if (projects.isEmpty) {
      toast('Create a project first');
      return;
    }
    final firstId = projects.first['project_id'];
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => TaskForm(
        initialProjectId: firstId is int ? firstId : int.tryParse('$firstId'),
      ),
    );
    if (created == true) _load(forceRefresh: true);
  }

  void _quickAddWorker() {
    showAddWorkerSheet(context, onAdded: () => _load(forceRefresh: true));
  }

  void _quickNotifications() {
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => const NotificationsPage()));
  }

  // ─────────────── Live blocks (spec PART B3–B4) ───────────────

  String _t(String en, String zh, String ms) => AppSettings.t(en, zh, ms);

  String get _scopeName {
    if (_dashPid == null) return _t('All projects', '全部项目', 'Semua projek');
    for (final p in projects) {
      if ('${p['project_id']}' == '$_dashPid') {
        return (p['project_name'] ?? '-').toString();
      }
    }
    return _t('All projects', '全部项目', 'Semua projek');
  }

  /// Greeting strip: today's date, the project scope selector and the
  /// notification bell (spec PART B3 hero).
  Widget _dashTopBar(bool isPhone) {
    final now = DateTime.now();
    final dateStr = '${now.day.toString().padLeft(2, '0')}/'
        '${now.month.toString().padLeft(2, '0')}/${now.year}';
    const weekdays = [
      ['Monday', '星期一', 'Isnin'],
      ['Tuesday', '星期二', 'Selasa'],
      ['Wednesday', '星期三', 'Rabu'],
      ['Thursday', '星期四', 'Khamis'],
      ['Friday', '星期五', 'Jumaat'],
      ['Saturday', '星期六', 'Sabtu'],
      ['Sunday', '星期日', 'Ahad'],
    ];
    final w = weekdays[(now.weekday - 1).clamp(0, 6)];
    final unread = (kpi['unread_notifications'] as num?)?.toInt() ?? 0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.bgCard,
        borderRadius: AppRadius.rMd,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(children: [
        Icon(Icons.calendar_today_rounded,
            size: 14, color: AppColors.textMuted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '${_t(w[0], w[1], w[2])}, $dateStr',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary),
          ),
        ),
        if (projects.isNotEmpty) _projectScopeSelector(isPhone),
        const SizedBox(width: 4),
        InkWell(
          onTap: _quickNotifications,
          borderRadius: AppRadius.rSm,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Stack(clipBehavior: Clip.none, children: [
              Icon(Icons.notifications_none_rounded,
                  size: 20, color: AppColors.textSecondary),
              if (unread > 0)
                Positioned(
                  right: -3,
                  top: -3,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    decoration: BoxDecoration(
                        color: AppColors.red,
                        borderRadius: BorderRadius.circular(8)),
                    child: Text('$unread',
                        style: GoogleFonts.inter(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: AppColors.onAccent)),
                  ),
                ),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _projectScopeSelector(bool isPhone) {
    return PopupMenuButton<int>(
      tooltip: _t('Filter by project', '按项目筛选', 'Tapis ikut projek'),
      onSelected: (v) {
        ProjectScope.select(v == -1 ? null : v);
      },
      itemBuilder: (_) => [
        PopupMenuItem<int>(
          value: -1,
          child: Text(_t('All projects', '全部项目', 'Semua projek')),
        ),
        for (final p in projects)
          PopupMenuItem<int>(
            value: (p['project_id'] as num?)?.toInt() ?? -1,
            child: Text((p['project_name'] ?? '-').toString(),
                overflow: TextOverflow.ellipsis),
          ),
      ],
      child: Container(
        constraints: BoxConstraints(maxWidth: isPhone ? 132 : 220),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: AppColors.bgMain,
          borderRadius: AppRadius.rSm,
          border: Border.all(color: AppColors.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: Text(
              _scopeName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textSecondary),
            ),
          ),
          Icon(Icons.arrow_drop_down_rounded,
              size: 16, color: AppColors.textMuted),
        ]),
      ),
    );
  }

  /// KPI grid: four headline numbers (total projects / active tasks /
  /// workers / attendance rate). Two columns on phone, four on desktop.
  /// Every value is pre-sanitised by the caller, so an empty dashboard renders
  /// four zero-value cards instead of an empty region or a crash.
  int _averageSiteProgress() {
    final values = <double>[];
    for (final item in projects) {
      if (item is Map && item['progress'] is num) {
        values.add((item['progress'] as num).toDouble().clamp(0, 100));
      }
    }
    if (values.isEmpty) return 0;
    return (values.reduce((a, b) => a + b) / values.length).round();
  }

  Widget _realtimeDashboardView({
    required int attendanceRate,
    required int siteProgress,
    required int totalProjects,
    required int tasksInProgress,
  }) {
    return LayoutBuilder(builder: (context, constraints) {
      final phone = constraints.maxWidth < 600;
      final cards = <Widget>[
        KpiCard(
          label: _t('Attendance Rate', '出勤率', 'Kadar Kehadiran'),
          value: '$attendanceRate%',
          sub: _t('Today', '今天', 'Hari ini'),
          icon: Icons.fact_check_rounded,
          iconColor: AppColors.purple,
          valueColor: attendanceRate >= 80 ? AppColors.green : AppColors.red,
        ),
        KpiCard(
          label: _t('Site Progress', '项目进度', 'Kemajuan Tapak'),
          value: '$siteProgress%',
          sub: _t('All projects', '全部项目', 'Semua projek'),
          icon: Icons.trending_up_rounded,
          iconColor: AppColors.green,
          valueColor: AppColors.green,
        ),
        KpiCard(
          label: _t('Total Projects', '总项目', 'Jumlah Projek'),
          value: '$totalProjects',
          sub: _t('Workspace total', '工作区总数', 'Jumlah ruang kerja'),
          icon: Icons.apartment_rounded,
          iconColor: AppColors.blue,
        ),
        KpiCard(
          label: _t('Tasks in Progress', '进行中任务', 'Tugasan Sedang Jalan'),
          value: '$tasksInProgress',
          sub: _t('Active work', '进行中', 'Kerja aktif'),
          icon: Icons.assignment_rounded,
          iconColor: AppColors.accentSolid,
        ),
      ];
      return RefreshIndicator(
        onRefresh: () => _load(forceRefresh: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(phone ? 16 : 24),
          children: [
            if (_loadError != null) ...[
              DashboardErrorBanner(
                message: AppStrings.t(failureKindOf(_loadError).descriptionKey),
                onRetry: () => _load(forceRefresh: true),
              ),
              const SizedBox(height: 12),
            ],
            _dashTopBar(phone),
            const SizedBox(height: 16),
            Text(
              _t('REAL-TIME DASHBOARD', '实时仪表板', 'PAPAN PEMUKA MASA NYATA'),
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w900,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            if (phone) ...[
              Row(children: [
                Expanded(child: cards[0]),
                const SizedBox(width: 12),
                Expanded(child: cards[1])
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: cards[2]),
                const SizedBox(width: 12),
                Expanded(child: cards[3])
              ]),
            ] else
              Row(children: [
                Expanded(child: cards[0]),
                const SizedBox(width: 12),
                Expanded(child: cards[1]),
                const SizedBox(width: 12),
                Expanded(child: cards[2]),
                const SizedBox(width: 12),
                Expanded(child: cards[3]),
              ]),
          ],
        ),
      );
    });
  }

  Widget _kpiGrid({
    required bool isPhone,
    required int totalProjects,
    required int inProgress,
    required int pending,
    required int? totalWorkers,
    required int onSite,
    required int todayRate,
    required int present,
    required int totalAtt,
  }) {
    final cards = <Widget>[
      KpiCard(
        label: _t('Total Projects', '总项目', 'Jumlah Projek'),
        value: '$totalProjects',
        sub: totalProjects > 0
            ? _t('$totalProjects in workspace', '工作区内全部项目',
                '$totalProjects dalam ruang kerja')
            : _t('No projects yet', '暂无项目', 'Tiada projek'),
        icon: Icons.apartment_rounded,
        iconColor: AppColors.blue,
      ),
      KpiCard(
        label: _t('Active Tasks', '进行中任务', 'Tugasan Aktif'),
        value: '$inProgress',
        sub: pending > 0
            ? _t('$pending pending', '$pending 项待办', '$pending tertunda')
            : _t('Nothing pending', '无待办事项', 'Tiada tertunda'),
        icon: Icons.assignment_rounded,
        iconColor: AppColors.accentSolid,
      ),
      KpiCard(
        label: _t('Total Workers', '工人总数', 'Jumlah Pekerja'),
        value: totalWorkers?.toString() ?? '—',
        sub: _t('$onSite on site today', '今日在岗 $onSite 人',
            '$onSite di tapak hari ini'),
        icon: Icons.groups_rounded,
        iconColor: AppColors.green,
      ),
      KpiCard(
        label: _t('Attendance Rate', '出勤率', 'Kadar Kehadiran'),
        value: '$todayRate%',
        sub: '$present/$totalAtt ${_t('present', '已出勤', 'hadir')}',
        icon: Icons.fact_check_rounded,
        iconColor: AppColors.purple,
        valueColor: todayRate >= 80
            ? AppColors.green
            : (todayRate >= 50 ? AppColors.textPrimary : AppColors.red),
      ),
    ];

    if (!isPhone) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(child: cards[i]),
            ],
          ],
        ),
      );
    }
    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 12),
              Expanded(child: cards[1]),
            ],
          ),
        ),
        const SizedBox(height: 12),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[2]),
              const SizedBox(width: 12),
              Expanded(child: cards[3]),
            ],
          ),
        ),
      ],
    );
  }

  Widget _projectStatusCard() {
    final scopedProjects = _dashPid == null
        ? projects
        : projects.where((p) => '${p['project_id']}' == '$_dashPid').toList();
    return LiveProjectStatusCard(
      projects: scopedProjects,
      onOpen: (project) {
        final id = (project['project_id'] as num?)?.toInt();
        if (id == null) return;
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => ProjectDetailPage(projectId: id)),
        );
      },
      onViewAll: () => Navigator.push(
          context, MaterialPageRoute(builder: (_) => const ProjectsPage())),
    );
  }

  /// Collapsible card: keeps secondary content one tap away instead of

  // ── KPI row builder ──
  /// Three headline numbers only — a first-time user should grasp the site

  // ── Upcoming Due Projects ──
  List _upcomingProjects() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final due = projects.where((p) {
      final status = (p['status'] as String? ?? '').toLowerCase();
      if (status == 'completed' || status == 'done') return false;
      final end = DateTime.tryParse((p['end_date'] as String?) ?? '');
      if (end == null) return false;
      final endDay = DateTime(end.year, end.month, end.day);
      return endDay.difference(today).inDays <= 30;
    }).toList();
    due.sort((a, b) {
      final da =
          DateTime.tryParse((a['end_date'] as String?) ?? '') ?? DateTime(9999);
      final db =
          DateTime.tryParse((b['end_date'] as String?) ?? '') ?? DateTime(9999);
      return da.compareTo(db);
    });
    return due;
  }
}
