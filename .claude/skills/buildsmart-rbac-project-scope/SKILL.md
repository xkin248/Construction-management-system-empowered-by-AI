---
name: buildsmart-rbac-project-scope
description: Review BuildSmart authentication, supervisor-worker permissions, project scoping, or protected file and evidence access when those boundaries change.
---

## Scope

BuildSmart currently has supervisor and worker accounts. Derive the exact
permissions from the backend code and tests for the changed feature; do not
invent an administrator role or permissions that the system does not implement.

## Review

- Enforce every sensitive action at the FastAPI/backend layer, not only by
  hiding a Flutter control. Review direct API calls as well as normal UI flows.
- Verify the authenticated actor can access the project, worker, task,
  attendance row, issue, notification, file, or evidence item named by an ID.
  Test cross-project and other-worker identifiers explicitly.
- Treat role changes, task reassignment, deletion, task review/reopen, files,
  photos, signed download links, and notification settings as sensitive flows.
- Preserve least privilege, correct 401/403 behavior, and any existing audit
  actor/time/reason fields. Never log JWTs, passwords, device identifiers,
  geolocation, or image paths unnecessarily.

## Verification

- Run `python -m pytest tests/test_authorization_scopes.py
  tests/test_auth_boundaries.py` from `construction_management_system_Backend`
  when the environment is available, plus focused tests for the changed feature.
- Do not alter real users, roles, credentials, cloud policies, or production
  records without explicit authorization. Report untested boundaries clearly.
