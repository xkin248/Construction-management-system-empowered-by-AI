import 'package:dio/dio.dart';

import 'api_service.dart';
import 'app_settings.dart';

String get taskCheckInRequired => AppSettings.t(
      'Check in to this project before uploading task work.',
      '请先在此项目上班打卡，再上传任务内容。',
      'Daftar masuk ke projek ini sebelum memuat naik tugasan.',
    );

/// Check before opening the camera. The server checks again when submitting.
Future<String?> taskUploadCheckInError({int? projectId}) async {
  try {
    final today = await ApiService().workerTodayAttendance();
    final attendance = today['attendance'];
    final activeProject = attendance is Map ? attendance['project_id'] : null;
    final id = activeProject is num
        ? activeProject.toInt()
        : int.tryParse('$activeProject');
    if (today['checked_in'] != true || (projectId != null && id != projectId)) {
      return taskCheckInRequired;
    }
    return null;
  } catch (_) {
    return AppSettings.t(
      'Could not check attendance. Check your connection and try again.',
      '无法确认考勤状态，请检查网络后重试。',
      'Tidak dapat menyemak kehadiran. Semak sambungan dan cuba lagi.',
    );
  }
}

String taskUploadError(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    final detail = data is Map ? data['detail']?.toString() : null;
    if (error.response?.statusCode == 403 &&
        detail == 'Check in to this project before uploading task work.') {
      return taskCheckInRequired;
    }
    if (detail != null && detail.isNotEmpty) return detail;
    return error.message ?? 'Request failed';
  }
  return error.toString();
}
