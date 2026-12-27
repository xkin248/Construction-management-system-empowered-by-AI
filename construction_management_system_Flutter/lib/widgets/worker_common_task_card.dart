import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../theme/app_theme.dart';
import 'w_status_chip.dart';
import 'worker_ui.dart';

/// Common-task tile (spec A7).
///
/// The status is always icon + word — `done` is only used for the tint and for
/// blocking taps, never as the sole carrier of meaning.
class WCommonTaskCard extends StatelessWidget {
  final String kind;
  final bool done;
  final bool busy;
  final bool allowDoneTap;

  /// Backend status string when the caller knows it (pending / in_progress /
  /// submitted / approved / rejected). Falls back to a value derived from
  /// [done] and [busy].
  final String? status;

  final VoidCallback? onTap;

  const WCommonTaskCard({
    super.key,
    required this.kind,
    required this.done,
    this.busy = false,
    this.allowDoneTap = false,
    this.status,
    this.onTap,
  });

  IconData get _icon {
    switch (kind) {
      case 'briefing':
        return Icons.groups_rounded;
      case 'toolbox':
        return Icons.handyman_rounded;
      case 'toolbox_return':
        return Icons.assignment_return_rounded;
      case 'housekeeping':
        return Icons.cleaning_services_rounded;
      case 'inspection':
        // Request for Inspection: a foreman photo task raised by the roster.
        return Icons.fact_check_rounded;
      default:
        return Icons.assignment_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final effective = (status != null && status!.isNotEmpty)
        ? status!
        : (done ? 'approved' : (busy ? 'in_progress' : 'pending'));
    final s = wStatusOf(effective);
    final tint = wStatusTint(s);
    final tappable = onTap != null && (!done || allowDoneTap) && !busy;

    return Material(
      color: done ? AppColors.green.withValues(alpha: 0.10) : AppColors.bgCard,
      borderRadius: AppRadius.rLg,
      child: InkWell(
        borderRadius: AppRadius.rLg,
        onTap: tappable ? onTap : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 96),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: AppRadius.rLg,
            border: Border.all(
              color: done ? AppColors.green : (busy ? tint : AppColors.border),
              width: done ? 2 : 1,
            ),
          ),
          child: Row(children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                  color: tint.withValues(alpha: 0.14), shape: BoxShape.circle),
              child: Icon(_icon, size: 28, color: tint),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      wCommonTaskTitle(kind),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                          color: AppColors.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      wCommonTaskHint(kind),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                          fontSize: 14, color: AppColors.textMuted),
                    ),
                  ]),
            ),
            const SizedBox(width: 8),
            if (busy)
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 3),
              )
            else
              WStatusChip(status: effective, compact: true),
          ]),
        ),
      ),
    );
  }
}

IconData wCommonTaskIcon(String kind) {
  switch (kind) {
    case 'briefing':
      return Icons.groups_rounded;
    case 'toolbox':
      return Icons.handyman_rounded;
    case 'toolbox_return':
      return Icons.assignment_return_rounded;
    case 'housekeeping':
      return Icons.cleaning_services_rounded;
    case 'inspection':
      return Icons.fact_check_rounded;
    default:
      return Icons.assignment_rounded;
  }
}

String wCommonTaskTitle(String kind) {
  switch (kind) {
    case 'briefing':
      return wT(en: 'BRIEFING', ms: 'BRIEFING', zh: '早会简报');
    case 'toolbox':
      return wT(en: 'TAKE TOOLBOX', ms: 'AMBIL KOTAK ALAT', zh: '领取工具箱');
    case 'toolbox_return':
      return wT(en: 'RETURN TOOLBOX', ms: 'PULANG KOTAK ALAT', zh: '归还工具箱');
    case 'housekeeping':
      return wT(en: 'CLEAN UP', ms: 'KEMAS', zh: '场地清理');
    case 'inspection':
      return wT(en: 'INSPECTION', ms: 'PEMERIKSAAN', zh: '检验申请');
    default:
      return wT(en: 'JOB', ms: 'KERJA', zh: '任务');
  }
}

String wCommonTaskHint(String kind) {
  switch (kind) {
    case 'briefing':
      return wT(en: 'Safety talk', ms: 'Taklimat pagi', zh: '安全交底');
    case 'toolbox':
      return wT(en: 'Photo when taking', ms: 'Foto semasa ambil', zh: '领取时拍照');
    case 'toolbox_return':
      return wT(
          en: 'Photo when returning', ms: 'Foto semasa pulang', zh: '归还时拍照');
    case 'housekeeping':
      return wT(en: 'Clean the site', ms: 'Kemas tapak', zh: '清理现场');
    case 'inspection':
      return wT(
          en: 'Photo for the manager',
          ms: 'Foto untuk pengurus',
          zh: '拍摄照片提交经理');
    default:
      return '';
  }
}
