import '../services/app_settings.dart';

String? autoAssignmentSpecialty(Map item) {
  final specialty = (item['detected_specialty'] ?? '').toString();
  if (specialty.isEmpty) return null;
  if (item['specialty_source'] == 'task_text') {
    return AppSettings.t('From task title/description: $specialty',
        '从任务名称或描述识别：$specialty', 'Daripada tajuk/penerangan: $specialty');
  }
  if (item['specialty_source'] == 'selected') {
    return AppSettings.t('Selected specialty: $specialty', '选择的专业：$specialty',
        'Kepakaran dipilih: $specialty');
  }
  return AppSettings.t('Task specialty: $specialty', '任务专业：$specialty',
      'Kepakaran tugas: $specialty');
}

/// Human-readable information from the server's manager-scoped recommendation.
String autoAssignmentReason(Map worker) {
  final specialty = (worker['matched_specialty'] ?? '').toString();
  final reason = (worker['reason'] ?? '').toString().toLowerCase();
  if (specialty.isNotEmpty) {
    return AppSettings.t('Specialty match: $specialty', '专业匹配：$specialty',
        'Kepakaran sepadan: $specialty');
  }
  if (reason.contains('support worker')) {
    return AppSettings.t(
        'Support worker; specialty not recorded — check qualifications',
        '辅助工人；未记录专业，请确认资质',
        'Pekerja sokongan; kepakaran tiada dalam rekod');
  }
  return AppSettings.t(
      'Required skill level matches', '技能等级符合要求', 'Tahap kemahiran sepadan');
}

String autoAssignmentWorkload(Map worker) {
  final active = (worker['active_task_count'] as num?)?.toInt() ?? 0;
  final other = (worker['other_project_task_count'] as num?)?.toInt() ?? 0;
  final label = active == 1 ? 'task' : 'tasks';
  return AppSettings.t(
      '$active unfinished $label · $other in other projects',
      '$active 个未完成任务 · 其中 $other 个在其他项目',
      '$active tugas belum selesai · $other dalam projek lain');
}

String autoAssignmentShortage(Map data) {
  final required = (data['required_count'] as num?)?.toInt() ?? 0;
  final eligible = (data['eligible_count'] as num?)?.toInt() ?? 0;
  final skill = (data['skill_eligible_count'] as num?)?.toInt() ?? 0;
  final shortfall = (required - eligible).clamp(0, required);
  final specialty = (data['detected_specialty'] ?? '').toString();
  final counts = AppSettings.t(
      'Need $required · found $eligible · short by $shortfall',
      '需要 $required 人 · 找到 $eligible 人 · 还差 $shortfall 人',
      'Perlu $required · dijumpai $eligible · kurang $shortfall');
  final reason = skill < required
      ? AppSettings.t('Not enough workers meet the required skill level.',
          '符合所需技能等级的工人人数不足。', 'Tahap kemahiran yang sesuai tidak mencukupi.')
      : specialty.isNotEmpty
          ? AppSettings.t(
              'Not enough workers match $specialty or the support requirement.',
              '符合 $specialty 专业或辅助要求的工人人数不足。',
              'Pekerja $specialty atau sokongan tidak mencukupi.')
          : AppSettings.t('Not enough eligible workers.', '符合条件的工人人数不足。',
              'Pekerja yang sesuai tidak mencukupi.');
  return '$counts\n$reason';
}
