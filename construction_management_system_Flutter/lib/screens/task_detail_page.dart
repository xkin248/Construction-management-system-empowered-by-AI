import 'package:flutter/material.dart';
import '../widgets/app_page_intro.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../services/app_settings.dart';
import '../services/task_status_notifier.dart';
import '../utils/date_helper.dart';
import '../l10n/app_strings.dart';
import '../constants/trade_levels.dart';
import '../widgets/tasks/assign_worker_tile.dart';
import '../widgets/tasks/timeline_tile.dart';
import '../widgets/task_form.dart';
import '../widgets/auto_assignment_info.dart';

// ──────────────── Task Detail Page ────────────────
class TaskDetailPage extends StatefulWidget {
  final Map task;
  final bool openPhotoAssigneeOnLoad;
  const TaskDetailPage(
      {super.key, required this.task, this.openPhotoAssigneeOnLoad = false});
  @override
  State<TaskDetailPage> createState() => _TaskDetailPageState();
}

class _TaskDetailPageState extends State<TaskDetailPage> {
  List _assignedWorkers = []; // currently-assigned workers (mutable)
  List _projectWorkers = []; // all workers in the project
  late Map _task;
  bool _autoAssigning = false; // auto-assign request in flight
  bool _editing = false;
  bool _assigningPhoto = false;
  bool _reviewing = false;
  List _logs = []; // task timeline entries (newest first)
  bool _logsLoading = true; // timeline fetch in flight
  double _progressInput = 50; // progress slider draft
  final _progressNoteCtrl = TextEditingController();
  final _reworkReasonCtrl = TextEditingController();
  // Completion evidence (worker's site photo). Kept in separate fields because
  // they are refreshed from the API: the list row this page is opened from can
  // be stale once the worker submits the photo from their phone.
  String? _completionPhotoUrl;
  String? _completionPhotoAt;
  String? _completionNote;

  @override
  void initState() {
    super.initState();
    _task = Map.from(widget.task);
    final raw = _task['assigned_workers'];
    if (raw is List && raw.isNotEmpty) {
      _assignedWorkers = raw.cast<Map>();
    } else {
      final single = _task['assigned_worker'] as Map?;
      if (single != null) _assignedWorkers = [single];
    }
    final p = (_task['progress'] as num?)?.toDouble();
    if (p != null) _progressInput = p.clamp(0, 100).toDouble();
    _readEvidence(_task);
    _loadWorkers();
    _loadLogs();
    // The list row this page is opened from may predate the worker's photo
    // submission, so pull the fresh row to show the latest evidence.
    if (widget.openPhotoAssigneeOnLoad) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final refreshed = await _refreshTaskFromServer();
        if (!mounted) return;
        if (!refreshed) {
          toast(AppSettings.t('Could not load task. Please try again.',
              '无法加载任务，请重试。', 'Tidak dapat memuatkan tugas. Sila cuba lagi.'));
          return;
        }
        final status = (_task['status'] ?? '').toString().toLowerCase();
        if (status == 'pending' ||
            status == 'in_progress' ||
            status == 'rejected') {
          await _assignCompletionPhoto();
        }
      });
    } else {
      _refreshTaskFromServer();
    }
  }

  /// Copy the completion-evidence fields out of a task payload.
  void _readEvidence(Map task) {
    _completionPhotoUrl = task['completion_photo_url'] as String?;
    _completionPhotoAt = task['completion_photo_at'] as String?;
    _completionNote = task['completion_note'] as String?;
  }

  /// Full-screen review of the completion photo (pinch to zoom).
  void _openEvidencePhoto() {
    final tid = (_task['task_id'] as num?)?.toInt();
    if (tid == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: AppColors.transparent,
        insetPadding: const EdgeInsets.all(12),
        child: InteractiveViewer(
          maxScale: 4,
          child: Image.network(
            ApiService().taskCompletionPhotoUrl(tid),
            headers: ApiService().authHeaders,
            fit: BoxFit.contain,
            errorBuilder: (c, e, s) => Text('Photo unavailable',
                style: GoogleFonts.inter(color: AppColors.onAccent)),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _progressNoteCtrl.dispose();
    _reworkReasonCtrl.dispose();
    super.dispose();
  }

  Future<bool> _loadWorkers() async {
    try {
      final projectId = _task['project_id'];
      if (projectId is! int) return false;
      _projectWorkers = await ApiService().getWorkers(pid: projectId);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Fetch the task timeline (status/progress history), newest first.
  Future<void> _loadLogs() async {
    final tid = _task['task_id'];
    if (tid == null) return;
    try {
      final logs = await ApiService().getTaskLogs(tid);
      if (!mounted) return;
      setState(() {
        _logs = logs;
        _logsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _logsLoading = false);
    }
  }

  /// Push the draft progress (+optional note) to the backend and refresh.
  Future<void> _saveProgress() async {
    final tid = _task['task_id'];
    if (tid == null) return;
    final p = _progressInput.round().clamp(0, 100);
    final note = _progressNoteCtrl.text.trim();
    try {
      await ApiService().updateTask(tid, {
        'progress': p,
        if (note.isNotEmpty) 'note': note,
      });
      _progressNoteCtrl.clear();
      toast(AppStrings.t('tasks.progressSaved'));
      // Signal the main list so it refreshes instead of showing stale
      // progress (the list lives in an IndexedStack inside HomeShell and
      // does not re-run initState when this detail page is popped).
      TaskStatusNotifier.notify();
      await _refreshTaskFromServer();
      await _loadLogs();
    } catch (e) {
      toast(AppStrings.t('tasks.progressSaveFailed'));
    }
  }

  Future<void> _saveAssignments(Set<int> workerIds) async {
    try {
      await ApiService().updateTask(_task['task_id'], {
        'worker_ids': workerIds.toList(),
      });
      // Restore selected objects using the full worker pool
      final pool = _projectWorkers;
      final selected = <Map>[];
      final seen = <int>{};
      for (final w in pool) {
        final id = w['worker_id'] as int?;
        if (id != null && workerIds.contains(id) && !seen.contains(id)) {
          seen.add(id);
          selected.add(w);
        }
      }
      setState(() => _assignedWorkers = selected);
      TaskStatusNotifier.notify();
      toast('${selected.length} ${AppStrings.t('tasks.assignedCount')}');
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      toast('${AppStrings.t('tasks.assignFailed')}: $e');
    }
  }

  Future<void> _unassign() async {
    try {
      await ApiService().updateTask(_task['task_id'], {'worker_ids': []});
      setState(() => _assignedWorkers = []);
      TaskStatusNotifier.notify();
      toast(AppStrings.t('tasks.unassignAll'));
    } catch (e) {
      toast('${AppStrings.t('tasks.assignFailed')}: $e');
    }
  }

  /// Re-fetch this task from the server and sync its worker display.
  Future<bool> _refreshTaskFromServer() async {
    final tid = _task['task_id'];
    if (tid is! int) return false;
    try {
      final fresh = await ApiService().getTask(tid);
      if (!mounted) return false;
      List assigned = [];
      final raw = fresh['assigned_workers'];
      if (raw is List && raw.isNotEmpty) {
        assigned = raw.cast<Map>();
      } else {
        final single = fresh['assigned_worker'] as Map?;
        if (single != null) assigned = [single];
      }
      setState(() {
        _task = fresh;
        _assignedWorkers = assigned;
        _readEvidence(_task);
      });
      return true;
    } catch (_) {
      // Refresh is best-effort; keep showing the current (possibly stale) data.
      return false;
    }
  }

  Future<void> _editTask() async {
    if (_editing) return;
    final tid = _task['task_id'];
    if (tid is! int) return;
    setState(() => _editing = true);
    try {
      // Never open an edit form populated from a stale list item.
      final latest = await ApiService().getTask(tid);
      if (!mounted) return;
      final saved = await showDialog<bool>(
        context: context,
        builder: (_) => TaskForm(task: Map<String, dynamic>.from(latest)),
      );
      if (saved != true || !mounted) return;
      TaskStatusNotifier.notify();
      final refreshed = await _refreshTaskFromServer();
      if (mounted && !refreshed) {
        toast(AppSettings.t(
            'Saved, but failed to refresh task details.',
            '已保存，但无法刷新任务详情。',
            'Disimpan, tetapi butiran tugas gagal dimuat semula.'));
      }
    } catch (_) {
      if (mounted)
        toast(AppSettings.t(
            'Could not load task for editing. Please try again.',
            '无法加载任务进行编辑，请重试。',
            'Tidak dapat memuatkan tugas untuk disunting. Sila cuba lagi.'));
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _assignCompletionPhoto() async {
    if (_assigningPhoto) return;
    final taskId = _task['task_id'];
    final projectId = _task['project_id'];
    if (taskId is! int || projectId is! int) return;
    setState(() => _assigningPhoto = true);
    try {
      final workers = await ApiService().getWorkers(pid: projectId);
      if (!mounted) return;
      final eligible = workers
          .whereType<Map>()
          .where((w) => w['project_id'] == projectId && w['worker_id'] is int)
          .toList();
      final selected = await showDialog<int>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: Text(AppSettings.t('Who will take the completion photo?',
              '谁负责拍摄完成照片？', 'Siapa akan mengambil foto penyiapan?')),
          children: [
            if (eligible.isEmpty)
              Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(AppSettings.t('No workers in this project.',
                      '该项目没有工人。', 'Tiada pekerja dalam projek ini.'))),
            ...eligible.map((w) => SimpleDialogOption(
                  onPressed: () =>
                      Navigator.pop(dialogContext, w['worker_id'] as int),
                  child: Text('${w['name'] ?? ''}'),
                )),
            if (_task['completion_assignee_worker_id'] != null)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, 0),
                child: Text(AppSettings.t('Clear photo responsibility',
                    '取消照片负责人', 'Kosongkan penanggungjawab foto')),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(AppSettings.t('Cancel', '取消', 'Batal')),
            ),
          ],
        ),
      );
      if (selected == null || !mounted) return;
      await ApiService()
          .assignCompletionPhoto(taskId, selected == 0 ? null : selected);
      TaskStatusNotifier.notify();
      final refreshed = await _refreshTaskFromServer();
      if (mounted)
        toast(refreshed
            ? AppSettings.t('Photo responsibility updated.', '照片负责人已更新。',
                'Penanggungjawab foto dikemas kini.')
            : AppSettings.t(
                'Saved, but failed to refresh task details.',
                '已保存，但无法刷新任务详情。',
                'Disimpan, tetapi butiran tugas gagal dimuat semula.'));
    } catch (_) {
      if (mounted)
        toast(AppSettings.t(
            'Could not assign photo responsibility. Please try again.',
            '无法指定照片负责人，请重试。',
            'Tidak dapat menetapkan penanggungjawab foto. Sila cuba lagi.'));
    } finally {
      if (mounted) setState(() => _assigningPhoto = false);
    }
  }

  Future<void> _reviewCompletion(String decision) async {
    if (_reviewing) return;
    final taskId = _task['task_id'];
    if (taskId is! int) return;
    String? reason;
    if (decision == 'rejected') {
      final controller = _reworkReasonCtrl;
      controller.clear();
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
              AppSettings.t('Request rework', '要求返工', 'Minta kerja semula')),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLines: 3,
            decoration: InputDecoration(
                labelText: AppSettings.t(
                    'Reason for rework', '返工原因', 'Sebab kerja semula')),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(AppSettings.t('Cancel', '取消', 'Batal'))),
            TextButton(
                onPressed: () {
                  if (controller.text.trim().isEmpty) {
                    toast(AppSettings.t('Please enter a reason.', '请输入返工原因。',
                        'Sila masukkan sebab.'));
                    return;
                  }
                  Navigator.pop(dialogContext, true);
                },
                child: Text(AppSettings.t(
                    'Request rework', '要求返工', 'Minta kerja semula'))),
          ],
        ),
      );
      reason = controller.text.trim();
      if (confirmed != true || !mounted) return;
    }
    setState(() => _reviewing = true);
    try {
      await ApiService().reviewTask(taskId, decision, reason: reason);
      TaskStatusNotifier.notify();
      final refreshed = await _refreshTaskFromServer();
      await _loadLogs();
      if (mounted) {
        toast(refreshed
            ? AppSettings.t('Review saved.', '审核已保存。', 'Semakan disimpan.')
            : AppSettings.t(
                'Saved, but failed to refresh task details.',
                '已保存，但无法刷新任务详情。',
                'Disimpan, tetapi butiran tugas gagal dimuat semula.'));
      }
    } catch (_) {
      if (mounted)
        toast(AppSettings.t('Could not save the review. Please try again.',
            '无法保存审核，请重试。', 'Tidak dapat menyimpan semakan. Sila cuba lagi.'));
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
  }

  Future<void> _deleteTask() async {
    final tid = widget.task['task_id'];
    if (tid == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppStrings.t('tasks.deleteConfirm')),
        content: Text(AppStrings.t('tasks.deleteConfirmBody')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.t('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.red),
            child: Text(AppStrings.t('common.delete')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ApiService().deleteTask(tid as int);
      toast(AppStrings.t('tasks.deleteSuccess'));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      toast('${AppStrings.t('tasks.deleteFailed')}: $e');
    }
  }

  Future<void> _autoAssign() async {
    if (_autoAssigning) return;
    final pid = _task['project_id'] as int?;
    final tid = _task['task_id'] as int?;
    if (pid == null || tid == null) {
      toast('Auto assign unavailable for this task');
      return;
    }
    if ((_task['required_specialty'] as String?)?.trim().isEmpty ?? true) {
      toast(AppSettings.t(
        'Edit the task and choose a specialty or None before auto-assigning.',
        '请先编辑任务并选择专业或 None，再自动分配。',
        'Sunting tugas dan pilih kepakaran atau Tiada sebelum auto-tugasan.',
      ));
      return;
    }
    final requiredWorkers = _task['required_workers'];
    if (requiredWorkers is! int ||
        requiredWorkers < 1 ||
        requiredWorkers > 20) {
      toast(AppSettings.t(
        'Edit the task and save Required Workers before auto-assigning.',
        '请先编辑任务并保存所需工人人数，再自动分配。',
        'Sunting tugas dan simpan bilangan pekerja sebelum auto-tugasan.',
      ));
      return;
    }
    setState(() => _autoAssigning = true);
    try {
      final result = await ApiService().aiAutoAssign(
        pid,
        taskIds: [tid],
        dryRun: false,
        sameProjectOnly: true,
      );
      // Backend guards against mis-assignment: low-confidence/vague tasks are
      // skipped with a reason instead of being randomly assigned.
      Map? skipped;
      final assignments = result['assignments'];
      if (assignments is List && assignments.isNotEmpty) {
        for (final x in assignments) {
          if (x is Map && x['task_id'] == tid) {
            if (x['skipped'] == true) skipped = Map.from(x);
            break;
          }
        }
        skipped ??= (assignments.first is Map &&
                (assignments.first as Map)['skipped'] == true)
            ? Map.from(assignments.first as Map)
            : null;
      }
      if (skipped != null) {
        final reason = (skipped['skip_reason'] as String?) ??
            'task text is too vague or no matching trade worker is available';
        if (mounted) _showAutoAssignSkipped(reason, skipped);
        return;
      }
      final item = _assignmentFor(result, tid);
      final chosen = item?['assigned_worker_ids'];
      if (chosen is! List || chosen.isEmpty) {
        if (mounted) _showAutoAssignSkipped('No workers were assigned.');
        return;
      }
      final refreshed = await _refreshTaskFromServer();
      if (mounted) {
        TaskStatusNotifier.notify();
        if (!refreshed) {
          toast(AppSettings.t('Assignment saved, but refresh failed.',
              '已分配，但刷新失败。', 'Tugasan disimpan, tetapi muat semula gagal.'));
        }
        if (item != null) await _showAutoAssignResult(item, tid);
      }
    } catch (e) {
      if (mounted) toast('Auto assign failed: $e');
    } finally {
      if (mounted) setState(() => _autoAssigning = false);
    }
  }

  Map? _assignmentFor(Map result, int taskId) {
    final list = result['assignments'];
    if (list is List) {
      for (final x in list) {
        if (x is Map && x['task_id'] == taskId) return Map.from(x);
      }
    }
    return null;
  }

  /// "Auto assigned to Ali (plumbing) - decided by trade rules 62%"
  ///
  /// The backend reports how the verdict was reached (rule / semantic / llm);
  /// surfacing it stops a degraded, rule-only run from looking like a model
  /// decision, which matters when the Gemini quota is exhausted.
  String _autoAssignSummary(Map? item) {
    final w = _assignedWorkers.isNotEmpty ? _assignedWorkers.first : null;
    final names = _assignedWorkers
        .whereType<Map>()
        .map((w) => (w['name'] ?? '').toString())
        .where((name) => name.isNotEmpty)
        .join(', ');
    final name = names.isNotEmpty ? names : 'worker';
    final itemTrade = item?['trade'] as String?;
    final rawTrade = (itemTrade != null && itemTrade.isNotEmpty)
        ? itemTrade
        : (w?['trade'] as String?);
    // Always show the resolved four-level label, never a legacy trade name and
    // never a raw dirty value (e.g. "426788") — unresolvable -> em dash.
    final trade = (rawTrade == null || rawTrade.trim().isEmpty)
        ? ''
        : (TradeLevels.strict(rawTrade) ?? '—');
    const labels = <String, String>{
      'llm': 'AI model',
      'semantic': 'semantic match',
      'rule': 'trade rules',
    };
    final source = (item?['decision_source'] as String?) ?? 'rule';
    final label = labels[source] ?? source;
    final conf = (item?['confidence'] as num?)?.toDouble();
    final buffer = StringBuffer('Auto assigned to $name');
    if (trade.isNotEmpty) buffer.write(' ($trade)');
    buffer.write(' - decided by $label');
    if (conf != null) buffer.write(' ${(conf * 100).round()}%');
    return buffer.toString();
  }

  Future<void> _showAutoAssignResult(Map item, int taskId) async {
    final selected =
        ((item['assigned_worker_ids'] as List?) ?? const []).toSet();
    final rows = ((item['suggested_workers'] as List?) ?? const [])
        .whereType<Map>()
        .where((worker) => selected.contains(worker['worker_id']))
        .toList();
    final links = ((item['undo_assignment_links'] as List?) ?? const [])
        .whereType<int>()
        .toList();
    final progressLog = item['undo_progress_log_id'];
    final undoWorkers = ((item['undo_worker_ids'] as List?) ?? const [])
        .whereType<int>()
        .toList();
    final undoStatus = item['undo_status'];
    final undoProgress = item['undo_progress'];
    final canUndo = links.isNotEmpty &&
        undoWorkers.isNotEmpty &&
        progressLog is int &&
        undoStatus is String;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppSettings.t('Workers auto-assigned', '已自动分配工人',
            'Pekerja ditugaskan secara automatik')),
        content: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_autoAssignSummary(item)),
                if (autoAssignmentSpecialty(item) case final specialty?)
                  Text(specialty),
                const SizedBox(height: 10),
                ...rows.map((worker) => Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                                '${worker['name'] ?? '-'} · ${worker['trade'] ?? '-'}',
                                style: GoogleFonts.inter(
                                    fontWeight: FontWeight.w700)),
                            Text(autoAssignmentReason(worker)),
                            Text(autoAssignmentWorkload(worker)),
                          ]),
                    )),
                Text(canUndo
                    ? AppSettings.t(
                        'Task counts are a workload reference, not proof of availability. Undo removes this task assignment only and works while it remains unchanged.',
                        '任务数量仅供参考，不代表工人一定有空。撤销只移除此任务的派工，保留项目关系；任务和分配须未改变。',
                        'Bilangan tugas ialah rujukan, bukan pengesahan ketersediaan.')
                    : AppSettings.t(
                        'Task counts are a workload reference, not proof of availability. Undo is unavailable for this assignment; use Adjust.',
                        '任务数量仅供参考，不代表工人一定有空。此分配无法直接撤销，可使用调整。',
                        'Bilangan tugas ialah rujukan. Buat asal tidak tersedia; gunakan Laraskan.')),
              ]),
        ),
        actions: [
          if (canUndo)
            TextButton(
                onPressed: () => Navigator.pop(ctx, 'undo'),
                child: Text(AppSettings.t('Undo', '撤销', 'Buat asal'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'adjust'),
              child: Text(AppSettings.t('Adjust', '调整', 'Laraskan'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'done'),
              child: Text(AppSettings.t('Done', '完成', 'Selesai'))),
        ],
      ),
    );
    if (!mounted) return;
    if (action == 'adjust') {
      final loaded = await _loadWorkers();
      if (!mounted) return;
      if (loaded) {
        _openAssignSheet();
      } else {
        toast(AppSettings.t('Could not load workers. Please try again.',
            '无法加载工人，请重试。', 'Tidak dapat memuatkan pekerja. Sila cuba lagi.'));
      }
    } else if (action == 'undo' &&
        progressLog is int &&
        links.isNotEmpty &&
        undoStatus is String) {
      try {
        await ApiService().undoAutoAssignment(taskId, links, undoWorkers,
            progressLog, undoStatus, undoProgress is int ? undoProgress : null);
        TaskStatusNotifier.notify();
        final refreshed = await _refreshTaskFromServer();
        await _loadLogs();
        if (mounted)
          toast(refreshed
              ? AppSettings.t('Auto-assignment undone.', '已撤销自动分配。',
                  'Auto-tugasan dibatalkan.')
              : AppSettings.t('Assignment undone, but refresh failed.',
                  '已撤销，但刷新失败。', 'Dibatalkan, tetapi muat semula gagal.'));
      } catch (_) {
        await _refreshTaskFromServer();
        if (mounted)
          toast(AppSettings.t(
              'Could not undo: the assignment or task may have changed. Refresh and adjust the workers.',
              '无法撤销：分配或任务可能已更改。请刷新后调整工人。',
              'Tidak dapat buat asal; tugasan mungkin telah berubah.'));
      }
    }
  }

  void _showAutoAssignSkipped(String reason, [Map? item]) {
    final lower = reason.toLowerCase();
    final isWorkerShortage = lower.contains('no worker with required') ||
        lower.contains('not enough workers match') ||
        lower.contains('no workers were assigned') ||
        lower.startsWith('need ');
    final explanation = item != null &&
            reason.startsWith('Need ') &&
            item['required_count'] is int &&
            item['eligible_count'] is int
        ? autoAssignmentShortage(item)
        : lower.contains('multiple specialties')
            ? AppSettings.t(
                'The task mentions multiple trades. Select the required specialty or split the work into separate tasks.',
                '任务包含多个工种。请选择所需专业，或把工作分成不同任务。',
                'Tugas melibatkan beberapa bidang. Pilih kepakaran atau asingkan tugas.')
            : lower.contains('not in the specialty list')
                ? AppSettings.t(
                    'A trade in the task is not in the Specialty list. Select a specialty or assign manually.',
                    '任务中的工种不在专业列表里。请选择专业或手动分配。',
                    'Bidang tugas tiada dalam senarai. Pilih kepakaran atau tugaskan secara manual.')
                : reason;
    final guidance = isWorkerShortage
        ? AppSettings.t(
            'Check that enough workers in Attendance have the required skill level and specialty.',
            '请检查 Attendance 工人名单，确保有足够工人的技能等级和专业符合要求。',
            'Pastikan pekerja dalam senarai kehadiran memenuhi tahap dan kepakaran yang diperlukan.')
        : AppSettings.t(
            'Review the task requirements and existing assignments, then try again.',
            '请检查任务要求和现有指派，然后重试。',
            'Semak keperluan dan tugasan sedia ada, kemudian cuba lagi.');
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(AppSettings.t(
            'Not auto-assigned', '未自动分配', 'Tidak ditugaskan secara automatik')),
        content: Text(
          '$explanation\n\n$guidance',
          style: GoogleFonts.inter(fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _openAssignSheet() async {
    if (!await _loadWorkers()) {
      if (mounted) {
        toast(AppSettings.t('Could not load workers. Please try again.',
            '无法加载工人，请重试。', 'Tidak dapat memuatkan pekerja. Sila cuba lagi.'));
      }
      return;
    }
    if (!mounted) return;
    // Current set of assigned worker_ids (checkbox toggles inside the sheet; save replaces all)
    final currentIds = _assignedWorkers
        .map((w) => w['worker_id'] as int?)
        .whereType<int>()
        .toSet();
    final selectedIds = <int>{...currentIds};

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => StatefulBuilder(builder: (ctx, setS) {
        return DraggableScrollableSheet(
          initialChildSize: 0.75,
          maxChildSize: 0.95,
          minChildSize: 0.4,
          builder: (_, sc) => Container(
            decoration: BoxDecoration(
              color: AppColors.bgCard,
              borderRadius: AppRadius.bSheet,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Handle bar
                Center(
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 12),
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                        color: AppColors.border, borderRadius: AppRadius.rHair),
                  ),
                ),
                Expanded(
                  child: ListView(
                    controller: sc,
                    padding: const EdgeInsets.only(bottom: 16),
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(AppStrings.t('tasks.assignWorkersTitle'),
                                  style: GoogleFonts.inter(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800)),
                              Text(_task['task_name'] ?? '',
                                  style: GoogleFonts.inter(
                                      fontSize: 14, color: AppColors.textMuted),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              const SizedBox(height: 6),
                              Text(
                                  AppSettings.t(
                                      'Manual selections may not meet the task requirements. Check qualifications.',
                                      '手动选择的工人可能不符合任务要求，请确认资质。',
                                      'Pilihan manual mungkin tidak memenuhi keperluan. Semak kelayakan.'),
                                  style: GoogleFonts.inter(
                                      fontSize: 12,
                                      color: AppColors.textMuted)),
                            ]),
                      ),
                      // All workers
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: Text(AppStrings.t('tasks.allWorkers'),
                            style: GoogleFonts.inter(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textSecondary)),
                      ),
                      ..._projectWorkers.map((w) => WorkerTile(
                            worker: w,
                            selected: selectedIds.contains(w['worker_id']),
                            onToggle: () {
                              setS(() {
                                final id = w['worker_id'] as int?;
                                if (id == null) return;
                                if (!selectedIds.add(id))
                                  selectedIds.remove(id);
                              });
                            },
                          )),
                    ],
                  ),
                ),
                // Save bar (replaces the entire assignment)
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  decoration: BoxDecoration(
                    color: AppColors.bgCard,
                    border: Border(top: BorderSide(color: AppColors.border)),
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () => _saveAssignments(selectedIds),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.accent,
                        foregroundColor: AppColors.accentInk,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape:
                            RoundedRectangleBorder(borderRadius: AppRadius.rMd),
                      ),
                      child: Text('Save Assignment (${selectedIds.length})',
                          style: GoogleFonts.inter(
                              fontSize: 14, fontWeight: FontWeight.w800)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext c) {
    final t = _task;
    final progress = (t['progress'] as num? ?? 0).toDouble();
    final status = t['status'] as String? ?? 'pending';
    final priority = t['priority'] as String? ?? 'medium';

    return Scaffold(
      appBar: AppBar(
        title: Text(AppStrings.t('tasks.taskDetails'),
            style: GoogleFonts.inter(fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            onPressed: _editing ? null : _editTask,
            tooltip: AppSettings.t('Edit task', '编辑任务', 'Sunting tugas'),
            icon: const Icon(Icons.edit_outlined),
          ),
          if (_assignedWorkers.isNotEmpty)
            TextButton(
              onPressed: _unassign,
              child: Text(AppStrings.t('tasks.unassign'),
                  style: GoogleFonts.inter(
                      color: AppColors.red,
                      fontWeight: FontWeight.w700,
                      fontSize: 13)),
            ),
          IconButton(
            onPressed: _deleteTask,
            tooltip: AppStrings.t('common.delete'),
            icon: Icon(Icons.delete_outline_rounded,
                color: AppColors.red, size: 20),
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        AppPageIntro(
          icon: Icons.assignment_turned_in_rounded,
          enTitle: 'TASK DETAILS',
          msTitle: 'BUTIRAN TUGAS',
          zhTitle: '任务详情',
          enSubtitle: 'Work progress, assigned team and timeline',
          msSubtitle: 'Kemajuan, pasukan dan rekod',
          zhSubtitle: '工作进度、团队和时间线',
          worker: false,
        ),
        const SizedBox(height: 14),
        // Status + priority pills
        Row(children: [
          statusPill(status),
          const SizedBox(width: 8),
          statusPill(priority),
        ]),
        const SizedBox(height: 12),

        // Task name
        Text(t['task_name'] ?? '-',
            style: GoogleFonts.inter(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: AppColors.textPrimary)),
        if ((t['description'] as String? ?? '').isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(t['description'],
              style: GoogleFonts.inter(
                  color: AppColors.textSecondary, fontSize: 13.5, height: 1.5)),
        ],
        const SizedBox(height: 24),

        if (status == 'pending' ||
            status == 'in_progress' ||
            status == 'rejected')
          sectionCard(
            margin: const EdgeInsets.only(bottom: 12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                  AppSettings.t('Completion photo responsibility', '完成照片负责人',
                      'Penanggungjawab foto penyiapan'),
                  style: GoogleFonts.inter(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(
                  _assignedWorkers
                          .whereType<Map>()
                          .where((w) =>
                              w['worker_id'] ==
                              t['completion_assignee_worker_id'])
                          .map((w) => '${w['name']}')
                          .firstOrNull ??
                      AppSettings.t('No worker designated', '尚未指定工人',
                          'Belum ada pekerja dipilih'),
                  style: GoogleFonts.inter(color: AppColors.textSecondary)),
              const SizedBox(height: 8),
              Text(
                  AppSettings.t(
                      'The selected worker will submit a photo for your review.',
                      '所选工人会提交照片供你审核。',
                      'Pekerja yang dipilih akan menghantar foto untuk semakan anda.'),
                  style: GoogleFonts.inter(
                      fontSize: 12, color: AppColors.textSecondary)),
              TextButton.icon(
                  onPressed: _assigningPhoto ? null : _assignCompletionPhoto,
                  icon: const Icon(Icons.person_add_alt_1),
                  label: Text(
                      AppSettings.t('Choose worker', '选择工人', 'Pilih pekerja'))),
            ]),
          ),

        // Progress card
        sectionCard(
            margin: const EdgeInsets.only(bottom: 12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.trending_up_rounded,
                    size: 16, color: AppColors.blue),
                const SizedBox(width: 8),
                Text(AppStrings.t('tasks.progress'),
                    style: GoogleFonts.inter(
                        fontSize: 13, fontWeight: FontWeight.w700)),
                const Spacer(),
                Text('${progress.toStringAsFixed(0)}%',
                    style: GoogleFonts.inter(
                        fontWeight: FontWeight.w800,
                        color: AppColors.blue,
                        fontSize: 15)),
              ]),
              const SizedBox(height: 12),
              ClipRRect(
                  borderRadius: AppRadius.rMd,
                  child: LinearProgressIndicator(
                    value: progress / 100,
                    minHeight: 10,
                    backgroundColor: AppColors.blueLight,
                    valueColor: AlwaysStoppedAnimation(AppColors.blue),
                  )),
            ])),

        // Completion evidence: the site photo the worker had to take before the
        // task could be marked done, plus its submission time. This is the
        // manager's review surface — without it the photo would be stored
        // but invisible.
        if (_completionPhotoUrl != null && _completionPhotoUrl!.isNotEmpty)
          sectionCard(
              margin: const EdgeInsets.only(bottom: 12),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Icon(Icons.photo_camera_outlined,
                          size: 16, color: AppColors.green),
                      const SizedBox(width: 8),
                      Text('Completion Photo',
                          style: GoogleFonts.inter(
                              fontSize: 13, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      Text(DateHelper.tryFormatShort(_completionPhotoAt),
                          style: GoogleFonts.inter(
                              fontSize: 12,
                              color: AppColors.textMuted,
                              fontWeight: FontWeight.w600)),
                    ]),
                    const SizedBox(height: 12),
                    GestureDetector(
                      onTap: _openEvidencePhoto,
                      child: ClipRRect(
                        borderRadius: AppRadius.rMd,
                        child: Image.network(
                          ApiService().taskCompletionPhotoUrl(
                              (_task['task_id'] as num).toInt()),
                          headers: ApiService().authHeaders,
                          height: 200,
                          width: double.infinity,
                          fit: BoxFit.cover,
                          loadingBuilder: (c, child, progress) =>
                              progress == null
                                  ? child
                                  : Container(
                                      height: 200,
                                      alignment: Alignment.center,
                                      color: AppColors.border,
                                      child: const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2)),
                                    ),
                          errorBuilder: (c, e, s) => Container(
                            height: 120,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                                color: AppColors.border,
                                borderRadius: AppRadius.rMd),
                            child: Text('Photo unavailable',
                                style: GoogleFonts.inter(
                                    fontSize: 12, color: AppColors.textMuted)),
                          ),
                        ),
                      ),
                    ),
                    if (_completionNote != null &&
                        _completionNote!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(_completionNote!,
                          style: GoogleFonts.inter(
                              fontSize: 13,
                              color: AppColors.textSecondary,
                              height: 1.4)),
                    ],
                  ])),

        if (status == 'submitted')
          sectionCard(
              margin: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(AppSettings.t(
                      'Review the worker’s completion photo before approving.',
                      '请先查看工人提交的完成照片，再决定是否通过。',
                      'Semak foto penyiapan pekerja sebelum meluluskan.')),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    ElevatedButton.icon(
                      onPressed: _reviewing
                          ? null
                          : () => _reviewCompletion('approved'),
                      icon: const Icon(Icons.verified_rounded),
                      label: Text(AppSettings.t('Approve', '通过', 'Luluskan')),
                    ),
                    OutlinedButton.icon(
                      onPressed: _reviewing
                          ? null
                          : () => _reviewCompletion('rejected'),
                      icon: const Icon(Icons.assignment_late_rounded),
                      label: Text(AppSettings.t(
                          'Request rework', '要求返工', 'Minta kerja semula')),
                    ),
                  ]),
                ],
              )),

        // Progress update entry (only while the task is in progress)
        if (status == 'in_progress')
          sectionCard(
              margin: const EdgeInsets.only(bottom: 12),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Icon(Icons.tune_rounded, size: 16, color: AppColors.blue),
                      const SizedBox(width: 8),
                      Text(AppStrings.t('tasks.updateProgress'),
                          style: GoogleFonts.inter(
                              fontSize: 13, fontWeight: FontWeight.w700)),
                    ]),
                    const SizedBox(height: 4),
                    Row(children: [
                      Expanded(
                          child: Slider(
                        value: _progressInput,
                        min: 0,
                        max: 100,
                        divisions: 20,
                        label: '${_progressInput.round()}%',
                        onChanged: (v) => setState(() => _progressInput = v),
                      )),
                      Text('${_progressInput.round()}%',
                          style: GoogleFonts.inter(
                              fontWeight: FontWeight.w800,
                              color: AppColors.blue,
                              fontSize: 14)),
                    ]),
                    TextField(
                      controller: _progressNoteCtrl,
                      maxLines: 2,
                      decoration: InputDecoration(
                        hintText: AppStrings.t('tasks.progressNoteHint'),
                        isDense: true,
                        border: OutlineInputBorder(borderRadius: AppRadius.rMd),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: _saveProgress,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.blue,
                            foregroundColor: AppColors.onAccent,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          child: Text(AppStrings.t('tasks.saveProgress'),
                              style: GoogleFonts.inter(
                                  fontWeight: FontWeight.w700, fontSize: 13)),
                        )),
                  ])),

        // Timeline: automatic status/progress history
        sectionCard(
            margin: const EdgeInsets.only(bottom: 12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.history_rounded,
                    size: 16, color: AppColors.textMuted),
                const SizedBox(width: 8),
                Text(AppStrings.t('tasks.timeline'),
                    style: GoogleFonts.inter(
                        fontSize: 13, fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 12),
              if (_logsLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Center(
                      child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))),
                ),
              if (!_logsLoading && _logs.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(AppStrings.t('tasks.noTimeline'),
                      style: GoogleFonts.inter(
                          fontSize: 13, color: AppColors.textMuted)),
                ),
              ..._logs.asMap().entries.map(
                  (e) => TimelineTile(entry: e.value, isFirst: e.key == 0)),
            ])),

        // Due date
        if (t['due_date'] != null)
          sectionCard(
              margin: const EdgeInsets.only(bottom: 12),
              child: Row(children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      color: AppColors.yellowLight,
                      borderRadius: AppRadius.rMd),
                  child: Icon(Icons.event_outlined,
                      size: 16, color: AppColors.yellow),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(AppStrings.t('tasks.dueDate'),
                            style: GoogleFonts.inter(
                                fontSize: 13,
                                color: AppColors.textMuted,
                                fontWeight: FontWeight.w600)),
                        Text(DateHelper.tryFormatShort(t['due_date']),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                                fontWeight: FontWeight.w700, fontSize: 14)),
                      ]),
                ),
              ])),

        // Assigned worker card
        sectionCard(
            margin: const EdgeInsets.only(bottom: 12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.person_outline_rounded,
                    size: 16, color: AppColors.textMuted),
                const SizedBox(width: 8),
                Text(AppStrings.t('tasks.assignedWorker'),
                    style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textSecondary)),
              ]),
              const SizedBox(height: 12),
              if (_assignedWorkers.isNotEmpty) ...[
                ..._assignedWorkers.map((w) => Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(children: [
                        initialsAvatar(w['name'] ?? '?', radius: 22),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(w['name'] ?? '-',
                                  style: GoogleFonts.inter(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15)),
                              Text(
                                  TradeLevels.strict(w['trade'] as String?) ??
                                      '—',
                                  style: GoogleFonts.inter(
                                      color: AppColors.textMuted,
                                      fontSize: 14)),
                            ])),
                        Icon(Icons.check_circle_rounded,
                            color: AppColors.green, size: 20),
                      ]),
                    )),
                const SizedBox(height: 8),
              ] else
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                          color: AppColors.border, shape: BoxShape.circle),
                      child: Icon(Icons.person_add_outlined,
                          color: AppColors.textMuted, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Text(AppStrings.t('tasks.noWorkerAssigned'),
                        style: GoogleFonts.inter(
                            color: AppColors.textMuted, fontSize: 13)),
                  ]),
                ),
              // Auto Assign (AI suggestion) button
              if (!_autoAssigning) ...[
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _autoAssign,
                    icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                    label: const Text('Auto Assign Worker',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 13)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: AppColors.accentInk,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape:
                          RoundedRectangleBorder(borderRadius: AppRadius.rMd),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                    AppSettings.t(
                        'Matches workers from the Attendance roster',
                        '从 Attendance 工人名单中匹配',
                        'Memadankan pekerja dalam senarai kehadiran'),
                    style: GoogleFonts.inter(
                        fontSize: 12, color: AppColors.textSecondary)),
                const SizedBox(height: 8),
              ] else ...[
                const SizedBox(height: 4),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: null,
                    icon: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppColors.accentInk),
                    ),
                    label: const Text('Assigning…',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 13)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.accent,
                      foregroundColor: AppColors.accentInk,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape:
                          RoundedRectangleBorder(borderRadius: AppRadius.rMd),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              // Change / Assign button
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _openAssignSheet,
                  icon: Icon(
                    _assignedWorkers.isNotEmpty
                        ? Icons.swap_horiz_rounded
                        : Icons.person_search_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _assignedWorkers.isNotEmpty
                        ? AppStrings.t('tasks.changeAssignment')
                        : AppStrings.t('tasks.assignWorker'),
                    style: GoogleFonts.inter(
                        fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.accent,
                    side: BorderSide(color: AppColors.accent),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: AppRadius.rMd),
                  ),
                ),
              ),
            ])),
      ]),
    );
  }
}
