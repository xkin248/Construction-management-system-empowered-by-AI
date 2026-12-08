---
name: buildsmart-api-contract
description: Keep BuildSmart FastAPI endpoints, schemas, data models, and Flutter API use compatible when changing a client-server workflow.
---

## Scope

The backend is in `construction_management_system_Backend` (FastAPI,
SQLAlchemy, Pydantic). The client contract is consumed primarily through
`construction_management_system_Flutter/lib/services/api_service.dart` and its
models/screens.

## Work

- Trace a changed flow through router, request/response schema, persistence
  model, service logic, and Flutter caller before editing. Identify the
  authoritative server-side validation and authorization point.
- Preserve endpoint paths, HTTP methods, JSON field names/types, authentication
  expectations, status codes, and error handling unless a deliberate coordinated
  breaking change is requested.
- Validate project identifiers, worker/task relationships, status values, and
  nullable fields at the API boundary. Do not rely on Flutter validation alone.
- Update client parsing and user-visible error/loading behavior together with a
  server contract change. Keep backwards compatibility when existing app builds
  may call the old contract.

## Verification

- Run the focused backend tests for the affected router/domain from
  `construction_management_system_Backend`, then run `flutter analyze` for a
  client change.
- Where a full app run is unavailable, report the request/response paths
  inspected and the integration gap.
- Do not run migrations, seed production data, or deploy an API without explicit
  user authorization.
