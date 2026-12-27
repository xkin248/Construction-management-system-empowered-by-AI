import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/api_service.dart';
import 'worker_common_task_page.dart';

class WorkerToolboxTakePage extends StatelessWidget {
  final int? dailyInstanceId;
  final int? projectId;
  final bool dailyDone;
  const WorkerToolboxTakePage(
      {super.key,
      this.dailyInstanceId,
      this.projectId,
      this.dailyDone = false});
  @override
  Widget build(BuildContext context) => ToolboxPhotoPage(
      kind: 'toolbox',
      instanceId: dailyInstanceId,
      projectId: projectId,
      done: dailyDone);
}

class ToolboxPhotoPage extends StatefulWidget {
  final String kind;
  final int? instanceId;
  final int? projectId;
  final bool done;
  const ToolboxPhotoPage(
      {super.key,
      required this.kind,
      this.instanceId,
      this.projectId,
      this.done = false});
  @override
  State<ToolboxPhotoPage> createState() => _ToolboxPhotoPageState();
}

class _ToolboxPhotoPageState extends State<ToolboxPhotoPage> {
  late Future<Map<String, dynamic>> _task;
  @override
  void initState() {
    super.initState();
    _task = _load();
  }

  Future<Map<String, dynamic>> _load() async {
    final projectId = widget.projectId ??
        (await SharedPreferences.getInstance()).getInt('project_id');
    if (widget.instanceId != null)
      return {
        'instance_id': widget.instanceId,
        'project_id': projectId,
        'status': widget.done ? 'done' : 'pending'
      };
    final data = await ApiService().commonTasksToday(projectId: projectId);
    final tasks = data['tasks'];
    if (tasks is List) {
      for (final row in tasks) {
        if (row is Map && row['task_kind'] == widget.kind)
          return Map<String, dynamic>.from(row);
      }
    }
    throw StateError('No toolbox task is available for this project today.');
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>>(
        future: _task,
        builder: (context, snapshot) {
          if (snapshot.hasError)
            return Scaffold(
                appBar: AppBar(),
                body: Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('Could not load toolbox task. Please try again.'),
                  TextButton(
                      onPressed: () => setState(() => _task = _load()),
                      child: const Text('Retry'))
                ])));
          if (!snapshot.hasData)
            return const Scaffold(
                body: Center(child: CircularProgressIndicator()));
          final task = snapshot.data!;
          return WorkerCommonTaskPage(
              instanceId: (task['instance_id'] as num).toInt(),
              projectId: (task['project_id'] as num?)?.toInt(),
              kind: widget.kind,
              initialStatus: (task['status'] ?? 'pending').toString());
        },
      );
}
