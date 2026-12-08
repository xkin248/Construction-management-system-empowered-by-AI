---
name: buildsmart-ai-integrity
description: Safely change or review BuildSmart AI task analysis, trade matching, auto-assignment, progress prediction, model artifacts, or AI decision logging.
---

## Scope

AI behavior spans `app/ai_service.py`, `app/routers/ai.py`,
`app/routers/ai_task.py`, trade data/artifacts, and `AIDecisionLog` records.
It assists construction decisions; it must not silently become the authority
for permissions, safety, or irreversible field actions.

## Work

- Preserve deterministic/fallback behavior, timeouts, and failure handling so a
  missing LLM or model artifact does not break ordinary task workflows.
- Keep AI output bounded by server-side validation and existing human
  supervisor review. Verify project scope and eligible workers before an
  assignment is persisted.
- Preserve decision-log fields needed to explain the source, confidence,
  override, timing, and outcome. Do not log secrets or more user data than the
  current feature requires.
- Treat model files and evaluation reports as versioned artifacts. Check format
  compatibility and documented evaluation evidence before replacing them; do
  not fabricate accuracy claims.

## Verification

- Run the relevant tests from `construction_management_system_Backend/tests`,
  including AI decision-log, LLM-rotation, and model-artifact tests when
  applicable.
- Do not retrain, overwrite checked-in artifacts, call paid external AI
  services, or rotate API keys without explicit authorization.
