import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../constants/trade_levels.dart';
import '../../services/app_settings.dart';
import '../../services/api_service.dart';
import '../../theme/app_theme.dart';
import '../a11y.dart';
import '../app_button.dart';
import 'attendance_photo_viewer.dart';
import 'demo_badge.dart';

/// One row of the supervisor attendance monitor (spec PART B8).
///
/// Shows the worker, the check-in/check-out clock, the project, the GPS
/// distance against the geofence, the derived review state and an entry point
/// to the on-site selfie (tap the thumbnail, or the button, for the full-size
/// picture).
///
/// The day summary endpoint (`/attendance/today`) does not carry the selfie URL
/// nor the distances, so the card loads `/attendance/worker/{id}/today` once
/// for present workers. `Image`-based widgets cannot send the bearer header, so
/// [AttendancePhotoThumb] streams the bytes through the API client.
class AttendanceLogCard extends StatefulWidget {
  const AttendanceLogCard({
    super.key,
    required this.row,
    this.fenceRadiusM,
    this.showProject = true,
    this.inGrid = false,
    this.detail,
    this.onSkillLevelChanged,
  });

  /// Row from `AttendanceSummary.rows` (worker + `today_status`).
  final Map row;

  /// Geofence radius of the worker's project, when known.
  final double? fenceRadiusM;
  final bool showProject;
  final bool inGrid;

  /// Pre-loaded `/attendance/worker/{id}/today` payload, if the parent already
  /// fetched it. When null the card fetches it itself.
  final Map? detail;

  /// Called with the level returned by the backend after a promote / demote,
  /// so the parent list can keep its cached `rows` in sync instead of showing
  /// the old level again on the next rebuild.
  final void Function(int workerId, String trade)? onSkillLevelChanged;

  @override
  State<AttendanceLogCard> createState() => _AttendanceLogCardState();
}

class _AttendanceLogCardState extends State<AttendanceLogCard> {
  Map? _detail;
  bool _loadingDetail = false;

  /// Current stored level of the worker (`general worker` … `foreman`), seeded
  /// from the row and replaced by the backend answer after every change.
  String? _trade;

  /// Which step is in flight (`promote` / `demote`), so exactly one of the two
  /// buttons shows a spinner and neither can be tapped twice.
  String? _busyDirection;

  bool get _busy => _busyDirection != null;

  @override
  void initState() {
    super.initState();
    _trade = widget.row['trade'] as String?;
    _detail = widget.detail;
    if (_detail == null && _hasLog) _fetchDetail();
  }

  @override
  void didUpdateWidget(covariant AttendanceLogCard old) {
    super.didUpdateWidget(old);
    // Adopt a level that changed elsewhere (pull-to-refresh, another device),
    // but never while our own PATCH is still on the wire.
    if (_busy) return;
    final incoming = widget.row['trade'] as String?;
    if (TradeLevels.normalise(incoming) != TradeLevels.normalise(_trade)) {
      _trade = incoming;
    }
  }

  bool get _hasLog => (widget.row['status'] ?? widget.row['today_status'] ?? 'absent') != 'absent';

  Future<void> _fetchDetail() async {
    final wid = widget.row['worker_id'];
    if (wid is! int) return;
    setState(() => _loadingDetail = true);
    try {
      final d = await ApiService().attendanceWorkerToday(wid);
      if (!mounted) return;
      setState(() {
        _detail = d;
        _loadingDetail = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingDetail = false);
    }
  }

  String get _levelLabel => TradeLevels.strict(_trade) ?? '—';

  /// Index of the current level on the four-step ladder, `-1` when the stored
  /// value is not one of the four levels (dirty data) — nothing can be stepped
  /// from there until it is fixed in the Workers screen.
  int get _levelIndex {
    final level = TradeLevels.normalise(_trade);
    return level == null ? -1 : TradeLevels.values.indexOf(level);
  }

  /// Promotes are blocked on `foreman` (top), demotes on `general worker`
  /// (bottom); both are blocked while another step is running or the level is
  /// unreadable.
  bool _stepBlocked({required bool up}) {
    if (_busy) return true;
    final idx = _levelIndex;
    if (idx < 0) return true;
    return up ? idx >= TradeLevels.values.length - 1 : idx <= 0;
  }

  /// Confirms, calls `PATCH /supervisor/workers/{id}/skill-level`, then shows
  /// the level the backend returned — never the level we predicted.
  Future<void> _changeLevel(String direction) async {
    final wid = widget.row['worker_id'];
    if (wid is! int || _busy) return;
    final up = direction == 'promote';
    if (_stepBlocked(up: up)) return;

    final idx = _levelIndex;
    final targetIdx = up ? idx + 1 : idx - 1;
    if (targetIdx < 0 || targetIdx >= TradeLevels.values.length) return;
    final target = TradeLevels.all[targetIdx];
    final name = (widget.row['name'] ?? '?').toString();

    final ok = await confirmAction(
      context,
      title: up
          ? AppSettings.t('Promote skill level?', '提升技能等级？', 'Naik taraf kemahiran?')
          : AppSettings.t('Demote skill level?', '降低技能等级？', 'Turun taraf kemahiran?'),
      recordName: '$name · $_levelLabel → ${target.label}',
      message: up
          ? AppSettings.t(
              'The worker moves one step up the ladder. You can demote them again if this was a mistake.',
              '该工人将在等级阶梯上升一级；若操作有误可再降回。',
              'Pekerja naik satu tahap. Anda boleh turunkan semula jika tersilap.',
            )
          : AppSettings.t(
              'The worker moves one step down the ladder. You can promote them again if this was a mistake.',
              '该工人将在等级阶梯下降一级；若操作有误可再升回。',
              'Pekerja turun satu tahap. Anda boleh naikkan semula jika tersilap.',
            ),
      confirmLabel: up
          ? AppSettings.t('Promote', '提升', 'Naik taraf')
          : AppSettings.t('Demote', '降低', 'Turun taraf'),
    );
    if (!ok || !mounted) return;

    setState(() => _busyDirection = direction);
    try {
      final resp = await ApiService().changeWorkerSkillLevel(wid, direction);
      final newTrade = (resp['trade'] as String?) ?? target.value;
      if (!mounted) return;
      setState(() {
        _trade = newTrade;
        _busyDirection = null;
      });
      final label = TradeLevels.strict(newTrade) ?? target.label;
      toast(AppSettings.t(
        '$name is now $label.',
        '$name 已调整为 $label。',
        '$name kini $label.',
      ));
      widget.onSkillLevelChanged?.call(wid, newTrade);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyDirection = null);
      toast(_skillLevelError(e));
    }
  }

  /// Readable reason for a failed step: 403 = not this supervisor's worker,
  /// 404 = worker gone, 422 = out of bounds on the ladder or invalid direction.
  String _skillLevelError(Object e) {
    if (e is DioException) {
      switch (e.response?.statusCode) {
        case 403:
          return AppSettings.t(
            'This worker is not on one of your projects, so you cannot change the level.',
            '该工人不属于你的项目，无法调整等级。',
            'Pekerja ini bukan dalam projek anda, tahap tidak boleh diubah.',
          );
        case 404:
          return AppSettings.t(
            'This worker no longer exists. Refresh the list and try again.',
            '该工人已不存在，请刷新列表后重试。',
            'Pekerja ini tidak lagi wujud. Muat semula senarai dan cuba lagi.',
          );
        case 422:
          return AppSettings.t(
            'This change is not allowed at the current skill level. Refresh and try again.',
            '当前技能等级不允许该调整，请刷新后重试。',
            'Perubahan ini tidak dibenarkan pada tahap semasa. Muat semula dan cuba lagi.',
          );
      }
    }
    return readableError(e);
  }

  /// One compact step button (up = promote, down = demote). Greyed out — but
  /// still laid out — at the ends of the ladder, so the ladder stays readable.
  Widget _stepButton({required bool up}) {
    final blocked = _stepBlocked(up: up);
    final action = up
        ? AppSettings.t('Promote', '提升', 'Naik taraf')
        : AppSettings.t('Demote', '降低', 'Turun taraf');
    final hint = _levelIndex < 0
        ? AppSettings.t(
            'Skill level is not set. Fix it in Workers first.',
            '技能等级未设置，请先在工人管理中修正。',
            'Tahap kemahiran belum ditetapkan. Betulkan dalam Pekerja dahulu.',
          )
        : blocked
            ? (up
                ? AppSettings.t('Already the highest level', '已是最高等级', 'Sudah tahap tertinggi')
                : AppSettings.t('Already the lowest level', '已是最低等级', 'Sudah tahap terendah'))
            : action;
    final fg = blocked
        ? AppColors.textMuted.withValues(alpha: 0.45)
        : (up ? AppColors.blue : AppColors.textSecondary);
    final loading = _busyDirection == (up ? 'promote' : 'demote');

    return Tooltip(
      message: hint,
      child: Semantics(
        button: true,
        enabled: !blocked,
        label: '$action · $_levelLabel',
        child: Material(
          color: AppColors.bgMain,
          borderRadius: AppRadius.rSm,
          child: InkWell(
            borderRadius: AppRadius.rSm,
            onTap: blocked ? null : () => _changeLevel(up ? 'promote' : 'demote'),
            child: Container(
              height: 24,
              width: 26,
              decoration: BoxDecoration(
                borderRadius: AppRadius.rSm,
                border: Border.all(color: AppColors.border),
              ),
              child: loading
                  ? Center(
                      child: SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.blue),
                      ),
                    )
                  : Icon(
                      up ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                      size: 14,
                      color: fg,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  String _fmtTime(Object? raw) {
    if (raw == null) return '—';
    final s = raw.toString();
    try {
      final d = DateTime.parse(s).toLocal();
      return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return s.length >= 16 ? s.substring(11, 16) : s;
    }
  }

  String _fmtMeters(double? m) {
    if (m == null) return '—';
    return m >= 1000 ? '${(m / 1000).toStringAsFixed(2)} km' : '${m.round()} m';
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final status = (row['status'] ?? row['today_status'] ?? 'absent') as String;
    final name = (row['name'] ?? '?') as String;
    final projectName = row['project'] is Map
        ? (row['project']['project_name'] as String? ?? '—')
        : (row['project_name'] as String? ?? '—');
    final hours = row['hours_today'];

    final inDist = _asDouble(_detail?['in_distance_m']);
    final outDist = _asDouble(_detail?['out_distance_m']);
    final outsideCount = (_detail?['out_of_fence_count'] ?? 0) as int;
    final radius = widget.fenceRadiusM;
    final worst = [inDist, outDist].whereType<double>().fold<double?>(null, (a, b) => a == null || b > a ? b : a);
    final bool? insideFence = (radius != null && worst != null) ? worst <= radius : null;
    final needsReview = (outsideCount > 0) || (insideFence == false);

    final inUrl = _detail?['in_photo_url'] as String?;
    final outUrl = _detail?['out_photo_url'] as String?;

    return sectionCard(
      margin: widget.inGrid ? EdgeInsets.zero : const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          initialsAvatar(name, radius: 19),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(
                    name,
                    style: GoogleFonts.inter(
                        fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                demoBadgeFor(row, const ['name', 'email']),
              ]),
              Row(children: [
                // Expanded (not Flexible) so the level text always takes the
                // remaining width and the ↑/↓ buttons stay pinned to the right
                // edge, instead of drifting with the label length.
                Expanded(
                  child: Text(
                    _levelLabel,
                    style: GoogleFonts.inter(fontSize: 12.5, color: AppColors.textMuted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                _stepButton(up: true),
                const SizedBox(width: 4),
                _stepButton(up: false),
              ]),
            ]),
          ),
          semanticStatus(statusPill(status), status),
        ]),
        if (widget.showProject) ...[
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.place_outlined, size: 12, color: AppColors.textMuted),
            const SizedBox(width: 4),
            Expanded(
              child: Text(projectName,
                  style: GoogleFonts.inter(fontSize: 12.5, color: AppColors.textSecondary),
                  overflow: TextOverflow.ellipsis),
            ),
          ]),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _timeChip(Icons.login_rounded,
                AppSettings.t('In', '上班', 'Masuk'), _fmtTime(row['check_in_time']), AppColors.green),
            _timeChip(Icons.logout_rounded,
                AppSettings.t('Out', '下班', 'Keluar'), _fmtTime(row['check_out_time']), AppColors.blue),
            if (hours != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(color: AppColors.accentLight, borderRadius: AppRadius.rSm),
                child: Text('${hours}h',
                    style: GoogleFonts.inter(
                        fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.accentText)),
              ),
          ],
        ),
        const SizedBox(height: 10),
        // ── Geofence evidence ──
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Icon(Icons.gps_fixed_rounded,
              size: 14,
              color: insideFence == null
                  ? AppColors.textMuted
                  : (insideFence ? AppColors.green : AppColors.red)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _loadingDetail && _detail == null
                  ? AppSettings.t('Reading GPS evidence…', '正在读取定位证据…', 'Membaca bukti GPS…')
                  : _hasLog
                      ? AppSettings.t(
                          'GPS ${_fmtMeters(inDist)} in · ${_fmtMeters(outDist)} out'
                              '${radius != null ? ' · fence ${radius.round()} m' : ''}',
                          '定位 上班 ${_fmtMeters(inDist)} · 下班 ${_fmtMeters(outDist)}'
                              '${radius != null ? ' · 围栏 ${radius.round()} 米' : ''}',
                          'GPS masuk ${_fmtMeters(inDist)} · keluar ${_fmtMeters(outDist)}',
                        )
                      : AppSettings.t('No log today', '今日无打卡记录', 'Tiada rekod hari ini'),
              style: GoogleFonts.inter(fontSize: 12, color: AppColors.textSecondary),
            ),
          ),
          if (_hasLog)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: insideFence == false ? AppColors.redLight : AppColors.greenLight,
                borderRadius: AppRadius.rSm,
              ),
              child: Text(
                insideFence == null
                    ? AppSettings.t('Unverified', '待核验', 'Belum disahkan')
                    : insideFence
                        ? AppSettings.t('Inside fence', '围栏内', 'Dalam pagar')
                        : AppSettings.t('Outside fence', '围栏外', 'Luar pagar'),
                style: GoogleFonts.inter(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: insideFence == false ? AppColors.red : AppColors.green,
                ),
              ),
            ),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Icon(needsReview ? Icons.fact_check_outlined : Icons.verified_outlined,
              size: 14, color: needsReview ? AppColors.yellow : AppColors.green),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              needsReview
                  ? AppSettings.t(
                      'Review needed${outsideCount > 0 ? ' · $outsideCount fence exit(s)' : ''}',
                      '需要审核${outsideCount > 0 ? ' · 越界 $outsideCount 次' : ''}',
                      'Perlu semakan${outsideCount > 0 ? ' · $outsideCount kali keluar pagar' : ''}',
                    )
                  : AppSettings.t('Fence check passed', '围栏校验通过', 'Semakan pagar lulus'),
              style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: needsReview ? AppColors.yellow : AppColors.green),
            ),
          ),
          if (_hasLog) ...[
            AttendancePhotoThumb(
              photoUrl: inUrl,
              label: AppSettings.t('In', '上班', 'Masuk'),
              size: 44,
            ),
            const SizedBox(width: 8),
            AttendancePhotoThumb(
              photoUrl: outUrl,
              label: AppSettings.t('Out', '下班', 'Keluar'),
              size: 44,
            ),
          ],
        ]),
      ]),
    );
  }

  double? _asDouble(Object? v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString());
  }

  Widget _timeChip(IconData icon, String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: AppRadius.rSm,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Text('$label $value',
            style: GoogleFonts.inter(
                fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
      ]),
    );
  }
}
