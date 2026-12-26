import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/app_strings.dart';
import '../theme/app_theme.dart';
import '../widgets/worker_ui.dart';
import '../theme/responsive.dart';
import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../services/project_cache.dart';
import '../services/photo_capture.dart';
import '../widgets/app_scrollbar.dart';
import '../widgets/worker_common_task_card.dart';
import 'attendance_geo_helper.dart';
import 'worker_common_task_page.dart';
import 'worker_task_detail_page.dart';
import 'worker_toolbox_page.dart';
import 'worker_attendance_page.dart';

class WorkerDashboardPage extends StatefulWidget {
  /// Lets the shell switch tabs from the dashboard shortcuts (0=Home,
  /// 1=Tasks, 2=Attendance, 3=Alerts). When null the dashboard pushes the
  /// standalone page instead, so the widget stays usable on its own.
  final void Function(int index, int subTab)? onNavigate;

  const WorkerDashboardPage({super.key, this.onNavigate});
  @override
  State<WorkerDashboardPage> createState() => _WorkerDashboardPageState();
}

class _WorkerDashboardPageState extends State<WorkerDashboardPage> {
  /// Worst GPS accuracy the backend accepts (`ATTENDANCE_MAX_GPS_ACCURACY_M`).
  static const double _maxAccuracyM = 50;

  /// Drives the always-available scrollbar of the dashboard scroll view.
  final ScrollController _scrollCtrl = ScrollController();

  bool _loadingAtt = true;
  bool _attendanceLoadError = false;
  bool _projectLoadError = false;
  bool _loadingProjects = false;
  bool _loadingTasks = true;
  bool _checkInLoading = false;
  bool _checkedIn = false;
  bool _checkedOut = false;
  int? _attendanceId;
  double _hoursToday = 0;
  String _checkInWindow = '08:00 - 10:30';
  String _checkOutWindow = '15:00 - 17:00';
  String _breakWindow = '12:00 - 13:00';
  String _workHours = '08:00 - 17:00';
  bool _windowEnforced = false;
  String _statusMsg = 'Tap the button below to check in with GPS geofencing';
  String? _inAt;
  String? _outAt;
  String _deviceType = 'web';
  String _deviceInfo = 'BuildSmart Web Client';
  String _deviceId = 'web-client';

  List _projects = [];
  int? _selectedProjectId;
  String? _workerName;

  Map? _taskBoard;
  Object? _taskBoardError;
  String _lastUpdated = '';
  Timer? _syncTimer;
  bool _syncingNow = false;
  bool _checkInError =
      false; // true when last check-in was rejected (outside fence)

  /// Today's daily jobs and any assigned inspection.
  List<Map<String, dynamic>> _commonTasks = [];
  bool _loadingCommonTasks = true;
  Object? _commonTasksError;
  bool _commonTasksNeedProjectAssignment = false;

  /// Collapse state for the secondary blocks (attendance detail, task list).

  @override
  void initState() {
    super.initState();
    AppColors.darkMode.addListener(_rebuild);
    AppSettings.lang.addListener(_rebuild);
    _initDevice();
    _loadAll();
    _startAutoSync();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    AppColors.darkMode.removeListener(_rebuild);
    AppSettings.lang.removeListener(_rebuild);
    _syncTimer?.cancel();
    super.dispose();
  }

  void _initDevice() {
    if (kIsWeb) {
      _deviceType = 'web';
      _deviceInfo = 'BuildSmart Web Client';
      _deviceId = 'web-client';
    } else {
      switch (defaultTargetPlatform) {
        case TargetPlatform.android:
          _deviceType = 'android';
          _deviceInfo = 'BuildSmart Android App';
          _deviceId = 'android-device';
          break;
        case TargetPlatform.iOS:
          _deviceType = 'ios';
          _deviceInfo = 'BuildSmart iOS App';
          _deviceId = 'ios-device';
          break;
        case TargetPlatform.windows:
          _deviceType = 'windows';
          _deviceInfo = 'BuildSmart Windows App';
          _deviceId = 'windows-device';
          break;
        default:
          _deviceType = 'unknown';
          _deviceInfo = 'BuildSmart Client';
          _deviceId = 'unknown-device';
      }
    }
  }

  Future<void> _loadAll() async {
    await Future.wait([
      () async {
        await _loadProjects();
        await _loadCommonTasks();
      }(),
      _loadAttendance(),
      _loadMe(),
      _loadTaskBoard(),
    ]);
  }

  /// Today's jobs. Opening this endpoint is also what creates the rows on
  /// the server, so the checklist exists even on a fresh install.
  Future<void> _loadCommonTasks() async {
    if (mounted) setState(() => _loadingCommonTasks = true);
    try {
      final r =
          await ApiService().commonTasksToday(projectId: _selectedProjectId);
      final raw = r['tasks'];
      final list = <Map<String, dynamic>>[];
      if (raw is List) {
        for (final e in raw) {
          if (e is Map && e['task_kind'] != 'briefing') {
            list.add(Map<String, dynamic>.from(e));
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _commonTasks = list;
        _commonTasksError = null;
        _commonTasksNeedProjectAssignment = false;
        _loadingCommonTasks = false;
      });
    } catch (e) {
      if (!mounted) return;
      final needsProjectAssignment = _isProjectAssignmentRequired(e);
      setState(() {
        if (needsProjectAssignment) _commonTasks = [];
        _commonTasksError = needsProjectAssignment ? null : e;
        _commonTasksNeedProjectAssignment = needsProjectAssignment;
        _loadingCommonTasks = false;
      });
    }
  }

  /// A new self-registered worker may exist before a manager assigns a
  /// project. The API deliberately refuses site-wide daily jobs in that case;
  /// it is an expected account state, not an offline failure.
  bool _isProjectAssignmentRequired(Object error) {
    if (error is! DioException || error.response?.statusCode != 400) {
      return false;
    }
    final data = error.response?.data;
    final detail = data is Map ? data['detail'] : data;
    return detail
            ?.toString()
            .toLowerCase()
            .contains('not assigned to a project') ??
        false;
  }

  bool _isCommonDone(Map<String, dynamic> t) {
    final s = (t['status'] ?? '').toString().toLowerCase();
    return s == 'done' || s == 'completed' || s == 'approved';
  }

  Future<void> _loadMe() async {
    try {
      final me = await ApiService().me();
      _workerName = me['name']?.toString();
    } catch (_) {}
  }

  Future<void> _loadProjects() async {
    if (mounted) setState(() => _loadingProjects = true);
    try {
      _projects = await ProjectCache.get(ApiService(), forceRefresh: true)
          .timeout(const Duration(seconds: 20));
      if (_projects.isEmpty) {
        _selectedProjectId = null;
      } else if (!_projects.any((p) => p['project_id'] == _selectedProjectId)) {
        final sp = await SharedPreferences.getInstance();
        final savedPid = sp.getInt('project_id');
        final exists = savedPid != null &&
            _projects.any((p) => p['project_id'] == savedPid);
        _selectedProjectId =
            exists ? savedPid : _projects.first['project_id'] as int;
        await sp.setInt('project_id', _selectedProjectId!);
      }
      if (mounted) setState(() => _projectLoadError = false);
    } catch (_) {
      if (mounted) setState(() => _projectLoadError = true);
    } finally {
      if (mounted) setState(() => _loadingProjects = false);
    }
  }

  Future<void> _loadAttendance() async {
    setState(() => _loadingAtt = true);
    try {
      final r = await ApiService()
          .workerTodayAttendance()
          .timeout(const Duration(seconds: 20));
      if (mounted) {
        setState(() {
          _attendanceLoadError = false;
          _checkedIn = r['checked_in'] ?? false;
          _checkedOut = r['checked_out'] ?? false;
          _hoursToday = (r['hours_today'] as num?)?.toDouble() ?? 0;
          _checkInWindow = r['check_in_window']?.toString() ?? _checkInWindow;
          _checkOutWindow =
              r['check_out_window']?.toString() ?? _checkOutWindow;
          _breakWindow = r['break_window']?.toString() ?? _breakWindow;
          _windowEnforced = r['window_enforced'] == true;
          final inWin = _checkInWindow.split(' - ');
          final outWin = _checkOutWindow.split(' - ');
          if (inWin.isNotEmpty && outWin.length > 1) {
            _workHours = '${inWin.first} - ${outWin.last}';
          }
          final att = r['attendance'] as Map?;
          final rawStatus =
              (r['status'] ?? att?['status'] ?? '').toString().toLowerCase();
          if (rawStatus == 'rejected') {
            // The server refused the last attempt (geofence / window). Never
            // report "checked in" in that case — surface the reason instead.
            _checkInError = true;
            _checkedIn = false;
            _checkedOut = false;
            _attendanceId = null;
            final reason = r['rejection_reason']?.toString();
            _statusMsg = (reason != null && reason.isNotEmpty)
                ? '❌ Check-in rejected — $reason'
                : '❌ Check-in rejected — you are outside the site geofence. '
                    'Move closer to the site and try again.';
          } else if (att != null) {
            _checkInError = false;
            _attendanceId = att['attendance_id'] as int?;
            final ci = att['check_in_time'];
            final co = att['check_out_time'] ?? att['checked_out_time'];
            _inAt = ci == null ? null : _fmtTime(ci);
            _outAt = co == null ? null : _fmtTime(co);
            final t = _checkedOut ? (co ?? ci) : ci;
            if (t != null) {
              final tt = _fmtTime(t);
              _statusMsg = _checkedOut
                  ? '👋 Checked out — completed today at $tt'
                  : '✅ Currently checked in — arrived at $tt';
            }
          } else {
            _checkInError = false;
            _attendanceId = null;
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _attendanceLoadError = true;
          _statusMsg = wT(
              en: 'Could not load attendance. Check your connection and retry.',
              ms: 'Kehadiran tidak dapat dimuat. Semak sambungan dan cuba lagi.',
              zh: '无法加载考勤。请检查网络并重试。');
        });
      }
    } finally {
      if (mounted) setState(() => _loadingAtt = false);
    }
  }

  Future<void> _loadTaskBoard() async {
    setState(() => _loadingTasks = true);
    try {
      final r = await ApiService().workerTaskBoard(refresh: true);
      if (mounted) {
        setState(() {
          _taskBoard = r;
          _taskBoardError = null;
          _lastUpdated = r['last_updated']?.toString() ?? '';
          _loadingTasks = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _taskBoardError = e;
          _loadingTasks = false;
        });
      }
    }
  }

  /// Open the worker task detail page; refresh the board when it reports a
  /// status/progress change so the card and the record never diverge.
  // ignore: unused_element
  Future<void> _openTask(Map<String, dynamic> task) async {
    final id = task['task_id'] ?? task['id'];
    final taskId = id is int ? id : int.tryParse(id?.toString() ?? '');
    if (taskId == null) {
      toast('Task id missing — cannot open details');
      return;
    }
    var changed = false;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WorkerTaskDetailPage(
        taskId: taskId,
        initial: task,
        onChanged: () => changed = true,
      ),
    ));
    if (changed && mounted) {
      await _loadTaskBoard();
    }
  }

  void _startAutoSync() {
    _syncTimer = Timer.periodic(const Duration(seconds: 30), (_) => _runSync());
  }

  Future<void> _runSync() async {
    if (_syncingNow) return;
    _syncingNow = true;
    try {
      final r =
          await ApiService().workerTasksSync(sinceLastUpdated: _lastUpdated);
      if (r['changed'] == true) {
        final newBoard = r['board'] as Map?;
        if (newBoard != null && mounted) {
          setState(() {
            _taskBoard = newBoard;
            _lastUpdated = r['last_updated']?.toString() ?? '';
          });
          final alert = r['alert']?.toString();
          if (alert != null && alert.isNotEmpty) {
            toast('⚠ Task Update: $alert');
          }
        }
      }
    } catch (_) {
    } finally {
      _syncingNow = false;
    }
  }

  Future<void> _doCheckIn() async {
    if (_selectedProjectId == null) {
      setState(() {
        _checkInError = true;
        _statusMsg = _loadingProjects
            ? wT(
                en: 'Loading your projects. Please wait.',
                ms: 'Memuat projek anda. Sila tunggu.',
                zh: '正在加载项目，请稍候。')
            : _projectLoadError
                ? wT(
                    en:
                        'Could not load your projects. Check your connection and retry.',
                    ms:
                        'Projek tidak dapat dimuat. Semak sambungan dan cuba lagi.',
                    zh: '无法加载项目。请检查网络并重试。')
                : wT(
                    en: 'No project is selected. Ask your manager to assign you to a project.',
                    ms: 'Tiada projek dipilih. Minta pengurus menugaskan projek.',
                    zh: '尚未选择项目。请联系经理分配项目。');
      });
      return;
    }
    // No web fallback on purpose: the browser build used to fake the GPS
    // position with the project centre, which defeated the geofence entirely.
    // Both conditions (inside the fence + a live selfie) are enforced now.
    setState(() {
      _checkInLoading = true;
      _checkInError = false;
      _statusMsg = 'Getting your location...';
    });
    try {
      // Same contract as _doCheckOut: the backend refuses mock fixes, accuracy
      // worse than ATTENDANCE_MAX_GPS_ACCURACY_M (50 m) and stale evidence, so
      // this entry point must report accuracy / mock flag / photo time too.
      double inLat;
      double inLng;
      double? inAccuracy;
      bool inMocked = false;
      {
        final fix = await GeoHelper.getCurrentFix(context);
        if (!mounted) return;
        if (fix == null) {
          setState(() {
            _checkInError = true;
            _statusMsg = kIsWeb
                ? 'Allow location in your browser and device settings, then try again.'
                : 'Allow location and turn on GPS to check in.';
            _checkInLoading = false;
          });
          return;
        }
        inLat = fix.lat;
        inLng = fix.lng;
        inAccuracy = fix.accuracy;
        inMocked = fix.isMocked;
        // Mirror the server's anti-fraud gate locally so a request that would
        // be refused with 400 never leaves the device.
        if (inMocked || (inAccuracy != null && inAccuracy > _maxAccuracyM)) {
          final blockedMsg = AppStrings.t(
              inMocked ? 'att.mockLocationBlocked' : 'att.gpsAccuracyBlocked');
          setState(() {
            _checkInError = true;
            _statusMsg = '❌ Check-in blocked — $blockedMsg';
            _checkInLoading = false;
          });
          toast('Check-in blocked: $blockedMsg');
          return;
        }
      }
      // Photo comes after a usable position: there is no point making the
      // worker take a selfie for a check-in that cannot be submitted.
      final photo = await _captureCheckInPhoto();
      if (photo == null) {
        if (mounted) setState(() => _checkInLoading = false);
        return;
      }
      // CapturedPhoto carries no timestamp, so stamp the instant the selfie
      // came back: the backend rejects anything older than 10 minutes.
      final photoTakenAtUtc = DateTime.now().toUtc();
      final r = await ApiService().workerCheckIn(
        projectId: _selectedProjectId!,
        lat: inLat,
        lng: inLng,
        deviceInfo: _deviceInfo,
        deviceType: _deviceType,
        deviceId: _deviceId,
        accuracyM: inAccuracy,
        isMockLocation: inMocked,
        photoTakenAt: photoTakenAtUtc.toIso8601String(),
        photoBase64: photo.base64,
        photoMimeType: photo.mimeType,
      );
      // The backend also answers 200 with status=rejected on some deployments,
      // so never trust the HTTP code alone — check what was really recorded.
      final inStatus = (r['status'] ?? '').toString().toLowerCase();
      if (inStatus != 'checked_in') {
        // "rejected" is the common case, but any unexpected status must not be
        // reported as success: the card has to mirror what the server stored.
        setState(() {
          _checkedIn = false;
          _checkedOut = false;
          _attendanceId = null;
          _checkInError = true;
          _statusMsg = inStatus == 'rejected'
              ? '❌ Check-in rejected — you are outside the site geofence. '
                  'Move closer to the site and try again.'
              : '❌ Check-in not recorded (server status: '
                  '${inStatus.isEmpty ? 'unknown' : inStatus}).';
          _checkInLoading = false;
        });
        final failure = _statusMsg;
        toast(inStatus == 'rejected'
            ? 'Check-in rejected — you are outside the site geofence'
            : 'Check-in was not recorded by the server');
        await _loadAttendance();
        if (mounted && !_checkedIn && !_attendanceLoadError) {
          setState(() {
            _checkInError = true;
            _statusMsg = failure;
          });
        }
        return;
      }
      setState(() {
        _checkedIn = true;
        _checkInError = false;
        _attendanceId = r['attendance_id'] as int?;
        _inAt = _fmtTime(r['check_in_time']);
        _statusMsg =
            'Checked in successfully at ${_fmtTime(r['check_in_time'])}';
        _checkInLoading = false;
      });
      toast('Checked in! Device: $_deviceType');
      // Re-sync with the server so the card can never drift from the record.
      await _loadAttendance();
    } on DioException catch (e) {
      setState(() {
        _checkedIn = false;
        _checkedOut = false;
        _attendanceId = null;
        _statusMsg = '❌ Check-in failed — ${_apiError(e)}';
        _checkInError = true;
        _checkInLoading = false;
      });
      final failure = _statusMsg;
      toast('Check-in failed: ${_apiError(e)}');
      await _loadAttendance();
      if (mounted && !_checkedIn && !_attendanceLoadError) {
        setState(() {
          _checkInError = true;
          _statusMsg = failure;
        });
      }
    } on GeoFixException catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMsg = e.message;
        _checkInError = true;
        _checkInLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMsg =
            'Check-in could not be completed. Check your connection and try again.';
        _checkInError = true;
        _checkInLoading = false;
      });
    }
  }

  /// Opens the camera for the mandatory check-in selfie.
  ///
  /// Returns null when the worker cancels or the camera is unavailable, after
  /// showing the reason — the caller then aborts the check-in.
  Future<CapturedPhoto?> _captureCheckInPhoto() async {
    setState(() =>
        _statusMsg = 'Opening camera — take a photo of yourself on site...');
    try {
      final photo = await PhotoCapture.takeSelfie(context);
      if (!mounted) return null;
      setState(() => _statusMsg = 'Photo captured, submitting check-in...');
      return photo;
    } on PhotoCaptureException catch (e) {
      if (!mounted) return null;
      if (!e.cancelled) toast(e.message);
      setState(() {
        _checkInError = true;
        _statusMsg = e.cancelled
            ? '❌ A photo of yourself is required to check in.'
            : '❌ ${e.message}';
      });
      return null;
    }
  }

  Future<void> _doCheckOut() async {
    if (_attendanceId == null) {
      toast('No active check-in found on the server. Refresh and try again.');
      await _loadAttendance();
      return;
    }
    setState(() {
      _checkInLoading = true;
      _checkInError = false;
      _statusMsg = 'Processing check-out...';
    });
    try {
      // Check-out must use the device's real position: sending the project
      // centre (as this used to) always passes the geofence and would mark a
      // worker as checked out while they are nowhere near the site.
      double outLat;
      double outLng;
      double? outAccuracy;
      bool outMocked = false;
      {
        final fix = await GeoHelper.getCurrentFix(context);
        if (!mounted) return;
        if (fix == null) {
          setState(() {
            _checkInError = true;
            _statusMsg =
                '❌ Check-out failed — location permission denied or GPS unavailable';
            _checkInLoading = false;
          });
          toast('Check-out failed: location unavailable');
          return;
        }
        outLat = fix.lat;
        outLng = fix.lng;
        outAccuracy = fix.accuracy;
        outMocked = fix.isMocked;
        // Mirror the server's anti-fraud gate locally so a request that would
        // be refused with 400 never leaves the device.
        if (outMocked || (outAccuracy != null && outAccuracy > _maxAccuracyM)) {
          setState(() {
            _checkInError = true;
            _statusMsg = outMocked
                ? '❌ Check-out blocked — mock location detected. Turn off any '
                    'fake-GPS app and try again.'
                : '❌ Check-out blocked — GPS accuracy is '
                    '±${outAccuracy!.toStringAsFixed(0)} m, which is worse than '
                    '$_maxAccuracyM m. Move to an open area and try again.';
            _checkInLoading = false;
          });
          toast(outMocked
              ? 'Check-out blocked: mock location detected'
              : 'Check-out blocked: GPS accuracy too poor');
          return;
        }
      }
      // Capture moment of the check-out evidence, stamped in UTC: the backend
      // refuses anything older than 10 minutes or in the future.
      final photoTakenAtUtc = DateTime.now().toUtc();
      final r = await ApiService().workerCheckOut(
        lat: outLat,
        lng: outLng,
        deviceInfo: _deviceInfo,
        deviceType: _deviceType,
        accuracyM: outAccuracy,
        isMockLocation: outMocked,
        photoTakenAt: photoTakenAtUtc.toIso8601String(),
      );
      if ((r['status'] ?? '').toString().toLowerCase() == 'rejected') {
        setState(() {
          _checkInError = true;
          _statusMsg = '❌ Check-out rejected — outside the site geofence. '
              'Your session is still open on the server.';
          _checkInLoading = false;
        });
        toast('Check-out rejected — you are outside the site geofence');
        await _loadAttendance();
        return;
      }
      setState(() {
        _checkedIn = false;
        _checkedOut = true;
        _checkInError = false;
        _attendanceId = null;
        _outAt = _fmtTime(r['check_out_time']);
        _statusMsg =
            '👋 Checked out at ${_fmtTime(r['check_out_time'])}. Thank you for today!';
        _checkInLoading = false;
      });
      toast('👋 Checked out successfully. See you tomorrow!');
      await _loadAttendance();
    } on DioException catch (e) {
      setState(() {
        _statusMsg = '❌ Check-out failed — ${_apiError(e)}';
        _checkInError = true;
        _checkInLoading = false;
      });
      toast('Check-out failed: ${_apiError(e)}');
      await _loadAttendance();
    } on GeoFixException catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMsg = e.message;
        _checkInError = true;
        _checkInLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMsg = 'Check-out could not be completed. Please try again.';
        _checkInError = true;
        _checkInLoading = false;
      });
    }
  }

  String _fmtNow() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  /// Extract HH:mm from backend time strings without crashing on short /
  /// unexpected formats (ISO "2026-08-23T19:29:58+08:00" or "19:29:58").
  String _fmtTime(Object? v) {
    if (v == null) return '—';
    final s = v.toString();
    if (s.length >= 16) return s.substring(11, 16);
    if (s.length >= 5) return s.substring(0, 5);
    return s;
  }

  /// Prefer the backend `detail` text over Dio's generic status-code message so
  /// the worker reads the real reason (geofence distance, "already checked in").
  String _apiError(DioException e) {
    final data = e.response?.data;
    if (data is Map && data['detail'] != null) return data['detail'].toString();
    if (data is String && data.isNotEmpty) return data;
    return e.message ?? 'unknown error';
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints:
            const BoxConstraints(maxWidth: AppBreakpoints.maxContentWidth),
        child: SizedBox(
          width: double.infinity,
          child: RefreshIndicator(onRefresh: _loadAll, child: _content()),
        ),
      ),
    );
  }

  // ignore: unused_element
  Widget _quickEntries() {
    return Row(children: [
      Expanded(
        child: _quickTile(
          icon: Icons.fingerprint_rounded,
          label: wT(en: 'ATTENDANCE', ms: 'KEDATANGAN', zh: '考勤'),
          sub: wT(en: 'Clock in', ms: 'Daftar masuk', zh: '上班打卡'),
          tint: AppColors.accentSolid,
          onTap: _openWorkerAttendance,
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: _quickTile(
          icon: Icons.health_and_safety_rounded,
          label: wT(en: 'DAILY SAFETY', ms: 'KESELAMATAN', zh: '每日安全'),
          sub: wT(en: 'Toolbox', ms: 'Kotak alat', zh: '工具箱'),
          tint: AppColors.green,
          onTap: _openDailySafety,
        ),
      ),
    ]);
  }

  Widget _quickTile({
    required IconData icon,
    required String label,
    required String sub,
    required Color tint,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: kWPrimaryTap,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.10),
          borderRadius: AppRadius.rLg,
          border: Border.all(color: tint, width: 2),
        ),
        child: Row(children: [
          Icon(icon, size: 28, color: tint),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  // The worker's two primary actions must stay readable in
                  // every supported language.  A second line is clearer than
                  // cutting a word such as "KESELAMATAN" into an ellipsis.
                  maxLines: 2,
                  overflow: TextOverflow.visible,
                  style: GoogleFonts.inter(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      color: AppColors.textPrimary),
                ),
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                      fontSize: 13, color: AppColors.textMuted),
                ),
              ],
            ),
          ),
        ]),
      ),
    );
  }

  void _openWorkerAttendance() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const WorkerAttendancePage()),
    );
  }

  Future<void> _openDailySafety() async {
    final match = _commonTasks
        .where((t) => (t['task_kind'] ?? '').toString() == 'toolbox')
        .toList();
    if (match.isEmpty) {
      toast(wT(
          en: 'NO SAFETY TASK TODAY',
          ms: 'TIADA TUGASAN KESELAMATAN',
          zh: '今日无安全任务'));
      return;
    }
    await _openCommonTask(match.first);
  }

  Widget _content() {
    return AppScrollbar(
      controller: _scrollCtrl,
      child: ListView(
        controller: _scrollCtrl,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
        children: [
          // Spec A3 order: greeting -> current site & status -> big
          // CLOCK IN / CLOCK OUT -> "N Tasks Today" -> the common tasks
          // -> ordinary task list.
          _greeting(),
          // Spec A3 §2: the current site comes before the clock button, so a
          // worker confirms where they are before checking in.
          _siteRow(),
          const SizedBox(height: 10),
          _checkCard(),
          const SizedBox(height: 14),
          _numbersRow(),
          const SizedBox(height: 10),
          _tasksSection(),
        ],
      ),
    );
  }

  // ──────────────── greeting (one short line) ────────────────
  Widget _greeting() {
    final name = (_workerName ?? '').trim();
    if (name.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Spec A3: the greeting itself ("Hi, <name>") is the first thing a
          // worker sees, always in the selected language.
          Text(
            wT(en: 'Hi,', ms: 'Hai,', zh: '你好，'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary),
          ),
          const SizedBox(height: 2),
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.inter(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: AppColors.navyText),
          ),
        ],
      ),
    );
  }

  // ──────────────── 0. today's jobs (big icon cards) ────────────────
  // ignore: unused_element
  Widget _commonTasksSection() {
    final doneCount = _commonTasks.where(_isCommonDone).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 8),
          child: Row(children: [
            Expanded(
              child: Text(
                wT(en: 'TODAY', ms: 'HARI INI', zh: '今日任务'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    color: AppColors.textPrimary),
              ),
            ),
            if (_commonTasks.isNotEmpty)
              Text(
                '$doneCount/${_commonTasks.length}',
                style: GoogleFonts.inter(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: doneCount == _commonTasks.length
                        ? AppColors.green
                        : AppColors.textSecondary),
              ),
            IconButton(
              iconSize: 24,
              color: AppColors.textSecondary,
              tooltip: wT(en: 'REFRESH', ms: 'MUAT SEMULA', zh: '刷新'),
              onPressed: _loadingCommonTasks ? null : _loadCommonTasks,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ]),
        ),
        if (_loadingCommonTasks && _commonTasks.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_commonTasksNeedProjectAssignment)
          _projectAssignmentHint()
        else if (_commonTasks.isEmpty)
          WErrorHint(
            title: wT(en: 'NO JOBS', ms: 'TIADA KERJA', zh: '暂无任务'),
            hint: _commonTasksError != null
                ? wT(
                    en: 'Could not load. Check network.',
                    ms: 'Gagal muat. Semak rangkaian.',
                    zh: '加载失败，请检查网络',
                  )
                : wT(
                    en: 'Tap to load today again.',
                    ms: 'Tekan untuk muat semula.',
                    zh: '点击重新加载今日任务',
                  ),
            onRetry: _loadCommonTasks,
          )
        else
          for (final t in _commonTasks) ...[
            WCommonTaskCard(
              kind: (t['task_kind'] ?? '').toString(),
              done: _isCommonDone(t),
              onTap: () => _openCommonTask(t),
            ),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _projectAssignmentHint() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.navyWash,
        borderRadius: AppRadius.rMd,
        border: Border.all(color: AppColors.navyBorder),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.business_center_outlined,
            size: 30, color: AppColors.navyText),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                wT(
                  en: 'WAITING FOR PROJECT ASSIGNMENT',
                  ms: 'MENUNGGU TUGASAN PROJEK',
                  zh: '等待分配项目',
                ),
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                wT(
                  en: 'Your account is ready. Ask your manager to assign you to a project.',
                  ms: 'Akaun anda sedia. Minta pengurus menugaskan anda ke projek.',
                  zh: '帐号已创建，请联系 manager 将您分配到项目。',
                ),
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textSecondary,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ]),
    );
  }

  /// Tapping a card opens its own page. The toolbox job goes to the toolbox hub
  /// (take / return), the other two go straight to the one-photo page.
  Future<void> _openCommonTask(Map<String, dynamic> t) async {
    final id = (t['instance_id'] as num?)?.toInt();
    if (id == null) return;
    final kind = (t['task_kind'] ?? '').toString();
    final done = _isCommonDone(t);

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
    await Future.wait([_loadCommonTasks(), _loadTaskBoard()]);
  }

  // ──────────────── 1. one big check-in / check-out action ────────────────
  Widget _checkCard() {
    final working = _checkedIn && !_checkedOut;
    final done = _checkedOut;
    final color = done
        ? AppColors.green
        : working
            ? AppColors.accent
            : AppColors.green;
    final icon = done
        ? Icons.check_rounded
        : working
            ? Icons.logout_rounded
            : Icons.login_rounded;
    final label = done
        ? wT(en: 'DONE', ms: 'SIAP', zh: '已完成')
        : working
            ? wT(en: 'CHECK OUT', ms: 'KELUAR', zh: '下班打卡')
            : wT(en: 'CHECK IN', ms: 'MASUK', zh: '上班打卡');
    final VoidCallback? onTap = _attendanceLoadError
        ? _loadAttendance
        : (_projectLoadError && _selectedProjectId == null && !working && !done
            ? _loadAll
            : (done ? null : (working ? _doCheckOut : _doCheckIn)));
    final waitingForProject =
        !working && !done && _selectedProjectId == null && _loadingProjects;
    final projectUnavailable = !_attendanceLoadError &&
        _projectLoadError &&
        !_loadingProjects &&
        _selectedProjectId == null &&
        !working &&
        !done;
    final buttonLabel = _attendanceLoadError
        ? wT(en: 'RETRY ATTENDANCE', ms: 'CUBA KEHADIRAN', zh: '重试考勤')
        : projectUnavailable
            ? wT(en: 'RETRY PROJECTS', ms: 'CUBA PROJEK', zh: '重试项目')
            : label;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.bgCard,
        borderRadius: AppRadius.rLg,
        border: Border.all(color: AppColors.border),
      ),
      child: Column(children: [
        WBigAction(
          icon: icon,
          label: _loadingAtt
              ? wT(
                  en: 'LOADING ATTENDANCE',
                  ms: 'MEMUAT KEHADIRAN',
                  zh: '正在加载考勤')
              : waitingForProject
                  ? wT(
                      en: 'LOADING PROJECTS', ms: 'MEMUAT PROJEK', zh: '正在加载项目')
                  : buttonLabel,
          color: color,
          height: 64,
          busy: _checkInLoading || _loadingAtt || waitingForProject,
          onTap: onTap,
        ),
        const SizedBox(height: 12),
        Tooltip(
          message: _statusMsg,
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              WChip(
                icon: Icons.schedule_rounded,
                label: (_outAt ?? _inAt ?? _fmtNow()),
                color: AppColors.blue,
              ),
              WChip(
                icon: Icons.timelapse_rounded,
                label: '${_hoursToday.toStringAsFixed(1)}h',
                color: AppColors.accent,
              ),
              if (working)
                WChip(
                  icon: Icons.gps_fixed_rounded,
                  label: 'GPS',
                  color: AppColors.green,
                ),
              if (_windowEnforced && _workHours.isNotEmpty)
                WChip(
                  icon: Icons.access_time_rounded,
                  label: _workHours,
                  color: AppColors.textSecondary,
                ),
            ],
          ),
        ),
        if (_checkInLoading) ...[
          const SizedBox(height: 12),
          Text(_statusMsg, textAlign: TextAlign.center),
        ],
        if (_checkInError || _attendanceLoadError || projectUnavailable) ...[
          const SizedBox(height: 12),
          WErrorHint(
            title: wT(
                en: 'ATTENDANCE NOT UPDATED',
                ms: 'KEHADIRAN BELUM DIKEMAS KINI',
                zh: '考勤未更新'),
            hint: projectUnavailable
                ? wT(
                    en: 'Could not load your projects. Check your connection and retry.',
                    ms: 'Projek tidak dapat dimuat. Semak sambungan dan cuba lagi.',
                    zh: '无法加载项目。请检查网络并重试。')
                : _statusMsg,
            onRetry: _checkInLoading ? null : onTap,
          ),
        ],
      ]),
    );
  }

  String? get _selectedProjectName {
    if (_selectedProjectId == null) return null;
    for (final p in _projects) {
      final m = Map<String, dynamic>.from(p as Map);
      if (m['project_id'] == _selectedProjectId) {
        return m['project_name']?.toString();
      }
    }
    return null;
  }

  Widget _siteRow() {
    final name = _selectedProjectName ??
        wT(en: 'SELECT SITE', ms: 'PILIH TAPAK', zh: '选择工地');
    return Material(
      color: AppColors.bgMain,
      borderRadius: AppRadius.rMd,
      child: InkWell(
        borderRadius: AppRadius.rMd,
        onTap: _pickSite,
        child: Container(
          height: kWRowTap,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            Icon(Icons.apartment_rounded, size: 26, color: AppColors.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary),
              ),
            ),
            Icon(Icons.swap_horiz_rounded,
                size: 24, color: AppColors.textMuted),
          ]),
        ),
      ),
    );
  }

  /// A dropdown is a literacy test; a list of big names is not.
  Future<void> _pickSite() async {
    if (_projects.isEmpty) {
      toast(wT(en: 'NO SITE', ms: 'TIADA TAPAK', zh: '暂无工地'));
      return;
    }
    final picked = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.bgCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(wT(en: 'MY SITE', ms: 'TAPAK SAYA', zh: '我的工地'),
                style: GoogleFonts.inter(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: AppColors.textPrimary)),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: _projects.map((p) {
                final m = Map<String, dynamic>.from(p as Map);
                final id = m['project_id'] as int;
                final selected = id == _selectedProjectId;
                return InkWell(
                  onTap: () => Navigator.pop(ctx, id),
                  child: Container(
                    height: kWRowTap,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(children: [
                      Icon(Icons.apartment_rounded,
                          size: 26,
                          color: selected
                              ? AppColors.accent
                              : AppColors.textMuted),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          m['project_name']?.toString() ?? 'Project $id',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.inter(
                              fontSize: 15,
                              fontWeight:
                                  selected ? FontWeight.w900 : FontWeight.w700,
                              color: AppColors.textPrimary),
                        ),
                      ),
                      if (selected)
                        Icon(Icons.check_circle_rounded,
                            size: 24, color: AppColors.green),
                    ]),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _selectedProjectId = picked);
    final sp = await SharedPreferences.getInstance();
    await sp.setInt('project_id', picked);
    await _loadCommonTasks();
  }

  // ──────────────── 2. two big numbers ────────────────
  int get _tasksLeft {
    final board = _taskBoard;
    if (board == null) return 0;
    final tasks = (board['tasks'] as List?) ?? [];
    final now = DateTime.now();
    return tasks.where((e) => wIsOpenTaskToday(e as Map, now: now)).length;
  }

  /// Spec A3: "N Tasks Today" has to read as a sentence, not just as a bare
  /// number tile, so it sits directly under the big CLOCK IN / CLOCK OUT action.
  Widget _numbersRow() {
    final left = _tasksLeft;
    final todayLabel = left == 1
        ? wT(en: 'TASK TODAY', ms: 'TUGAS HARI INI', zh: '今日任务')
        : wT(en: 'TASKS TODAY', ms: 'TUGAS HARI INI', zh: '今日任务');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                '$left',
                style: GoogleFonts.inter(
                    fontSize: 26,
                    fontWeight: FontWeight.w900,
                    color: AppColors.navyText),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  todayLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textSecondary),
                ),
              ),
            ],
          ),
        ),
        Row(children: [
          Expanded(
            child: WNumberTile(
              icon: Icons.checklist_rounded,
              value: '$left',
              label: wT(en: 'LEFT', ms: 'BAKI', zh: '剩余'),
              color: AppColors.accent,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: WNumberTile(
              icon: Icons.schedule_rounded,
              value: '${_hoursToday.toStringAsFixed(1)}h',
              label: wT(en: 'HOURS', ms: 'JAM', zh: '工时'),
              color: AppColors.blue,
            ),
          ),
        ]),
      ],
    );
  }

  // ──────────────── 3. three task rows + one big "all tasks" ────────────────
  Widget _tasksSection() {
    if (_loadingTasks && _taskBoard == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_taskBoardError != null && _taskBoard == null) {
      return WErrorHint(
        title: wT(en: 'NO SIGNAL', ms: 'TIADA ISYARAT', zh: '网络不通'),
        hint: wT(
            en: 'Check internet. Try again.',
            ms: 'Semak internet. Cuba lagi.',
            zh: '检查网络后再试'),
        onRetry: _loadTaskBoard,
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      WBigAction(
        icon: Icons.list_alt_rounded,
        label: wT(en: 'ALL TASKS', ms: 'SEMUA', zh: '全部任务'),
        color: AppColors.blue,
        height: kWPrimaryTap,
        onTap: _openTasksTab,
      ),
    ]);
  }

  void _openTasksTab() {
    widget.onNavigate?.call(1, 0);
  }
}
