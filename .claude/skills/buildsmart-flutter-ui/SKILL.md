---
name: buildsmart-flutter-ui
description: Maintain and verify BuildSmart Flutter screens, widgets, theme, responsive layout, or localization changes. Use when editing construction_management_system_Flutter/lib UI code.
---

## Scope

The Flutter client lives in `construction_management_system_Flutter`. It serves
both supervisor and worker journeys across mobile, web, and desktop targets.
Treat `DESIGN.md`, `lib/theme/app_theme.dart`, and `lib/theme/responsive.dart`
as the visual-system source of truth.

## Work

- Preserve the separate supervisor and worker navigation flows and the active
  project context. Do not use a hidden client control as authorization; the
  backend remains authoritative.
- Use the existing theme tokens, responsive breakpoints, semantic status
  colours, and localized strings. Do not introduce raw colours or unrelated
  visual styles when an existing token fits.
- For changed flows, cover loading, empty, error, retry, and permission-denied
  states as applicable. Check narrow and wide layouts and accessible tap sizes,
  labels, contrast, and keyboard behavior where the target supports them.
- Keep API parsing, secure token handling, and failure messages aligned with
  the current backend contract. Do not expose tokens, URLs with credentials, or
  private evidence paths in the UI or logs.

## Verification

- Format the changed Dart files, then run `flutter analyze` from
  `construction_management_system_Flutter`.
- Add or update a focused widget/unit test when practical. If no Flutter test
  suite covers the affected path, state that limitation rather than claiming UI
  behavior was tested.
- Do not initiate signed release builds or use Firebase/signing secrets unless
  the user explicitly asks.
