---
name: buildsmart-field-evidence-workflows
description: Protect BuildSmart construction field workflows involving task progress, review or reopen, attendance, geofence and photo evidence, safety, common tasks, or toolbox records.
---

## Scope

These workflows are evidence-bearing records, not just UI status toggles. Key
backend modules include `app/routers/ai_task.py`, `attendance.py`,
`common_task.py`, `safety.py`, `app/task_status.py`, and the related models.

## Work

- Map the current allowed state transitions before changing one. Both
  `approved` and legacy `completed` are terminal task states; preserve their
  downstream KPI/report behavior unless requirements explicitly change it.
- Keep task completion evidence, supervisor review/reopen actions, progress
  logs, actor identity, timestamps, and required reasons internally coherent.
  A privileged reopen must not erase the prior evidence trail.
- Preserve project and worker ownership when assigning or completing tasks.
  Exercise duplicate, stale, cross-project, and unauthorized requests.
- For attendance, common daily work, and toolbox handover, retain the relevant
  date/project identity, geofence verdict, photo-evidence association, and
  idempotency/uniqueness rules. Treat captured photos and location data as
  sensitive personal data.
- Do not weaken safety incident handling or turn AI suggestions into an
  unreviewed field action.

## Verification

- Run relevant focused backend tests such as `test_task_reopen.py`,
  `test_task_progress_logs.py`, and `test_task_detail_endpoint.py` when they
  cover the change. Add a regression test for an altered state rule when
  practical.
- Never upload, delete, or alter real attendance, task, or photo evidence
  without explicit user approval.
