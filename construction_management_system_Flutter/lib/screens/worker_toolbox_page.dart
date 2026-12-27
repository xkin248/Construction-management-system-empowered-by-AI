import 'package:flutter/material.dart';
import 'worker_toolbox_take_page.dart';
import 'worker_toolbox_return_page.dart';

class WorkerToolboxPage extends StatelessWidget {
  final int? dailyInstanceId;
  final int? projectId;
  final bool dailyDone;
  const WorkerToolboxPage(
      {super.key,
      this.dailyInstanceId,
      this.projectId,
      this.dailyDone = false});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('TOOLBOX')),
        body: SafeArea(
            child: ListView(padding: const EdgeInsets.all(20), children: [
          ListTile(
              title: const Text('TAKE TOOLBOX'),
              leading: const Icon(Icons.handyman),
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => WorkerToolboxTakePage(
                          dailyInstanceId: dailyInstanceId,
                          projectId: projectId,
                          dailyDone: dailyDone)))),
          ListTile(
              title: const Text('RETURN TOOLBOX'),
              leading: const Icon(Icons.assignment_return),
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) =>
                          WorkerToolboxReturnPage(projectId: projectId)))),
        ])),
      );
}
