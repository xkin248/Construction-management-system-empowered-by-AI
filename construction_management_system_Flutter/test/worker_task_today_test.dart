import 'package:buildsmart/widgets/worker_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 24, 15);

  test('today includes overdue, due today and undated tasks', () {
    expect(wIsTaskDueToday({'due_date': '2026-12-23'}, now: now), isTrue);
    expect(wIsTaskDueToday({'due_date': '2026-12-24T23:59:59.999'}, now: now),
        isTrue);
    expect(wIsTaskDueToday({}, now: now), isTrue);
    expect(wIsTaskDueToday({'due': 'invalid'}, now: now), isTrue);
  });

  test('future tasks are upcoming and terminal statuses are excluded', () {
    expect(wIsTaskDueToday({'due_date': '2026-12-25'}, now: now), isFalse);
    expect(wIsTerminalStatus('approved'), isTrue);
    expect(wIsTerminalStatus('completed'), isTrue);
    expect(wIsTerminalStatus('pending'), isFalse);
  });

  test('dashboard count agrees with open Today tasks', () {
    final tasks = [
      {'due_date': '2026-12-24', 'status': 'pending'},
      {'due_date': '2026-12-25', 'status': 'pending'},
      {'due_date': '2026-12-24', 'status': 'approved'},
      {'status': 'in_progress'},
    ];
    expect(tasks.where((task) => wIsOpenTaskToday(task, now: now)).length, 2);
  });
}
