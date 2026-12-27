import 'package:flutter/material.dart';
import 'worker_toolbox_take_page.dart';

class WorkerToolboxReturnPage extends StatelessWidget {
  final int? projectId;
  const WorkerToolboxReturnPage({super.key, this.projectId});
  @override
  Widget build(BuildContext context) =>
      ToolboxPhotoPage(kind: 'toolbox_return', projectId: projectId);
}
