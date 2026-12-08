---
name: buildsmart-release-ops
description: Review BuildSmart release, deployment, environment, migration, Docker, Render, or CI changes before a demo or delivery.
---

## Scope

Relevant deployment material includes `render.yaml`, the backend `Dockerfile`,
requirements files, `.env.example`, migrations, and CI workflows. This skill is
for release readiness and configuration review, not automatic deployment.

## Review

- Compare environment-variable names and defaults with `.env.example`; never
  place credentials, Firebase configuration, API keys, database URLs, signing
  files, or uploaded evidence in tracked source.
- Check dependency, runtime, health/start, storage, and migration changes for
  reproducibility and safe failure behavior. Migrations must be reviewed for
  idempotency, data preservation, and rollback implications.
- Verify backend and Flutter build/test commands that the repository actually
  supports. The Flutter project currently has no committed test suite; record
  that as a coverage gap rather than inventing a passing test result.
- For an FYP demo, verify representative supervisor and worker flows, error
  states, test/demo data safety, and the difference between verified and
  unverified claims.

## Outcome and limits

- Return a readiness table with check, evidence, result, risk, and any unrun
  check with its reason.
- Do not deploy, migrate a live database, upload releases, alter cloud services,
  or use signing/production secrets without explicit user approval.
