# QA evidence — codex/fixly-integration union

Candidate: union of `phase2-security-rules` `308d9a9` +
`phase2-outbox` `69ad132` + `phase2-locality` `3cda820` on main
`a2d9204`, plus QA fixes (functional-failure fixes, 18 tracked
screenshot goldens, portable golden-test fonts). Recorded 2026-12-21.
Main and live Firebase rules untouched; nothing published.
No GitHub Actions run/status exists for this branch — CI is
**unverified**; all results below are local runs.

## Reproducible commands

```bash
# Flutter (repo root, clean checkout of this branch)
flutter pub get
flutter analyze
flutter test

# Baseline comparison (main a2d9204, separate clean checkout/worktree)
git worktree add ../fixly-main a2d9204
cd ../fixly-main && flutter pub get && flutter test

# Web admin
cd web-admin && npm install && npm run build

# Firestore emulator rules suites (see firebase/rules-tests/README.md)
cd firebase/rules-tests && npm install && npm test
```

Golden-test fonts are portable: `test/screenshots_test.dart` loads
Roboto + MaterialIcons from the Flutter SDK's
`bin/cache/artifacts/material_fonts` (located via `FLUTTER_ROOT` or
by walking up from the test-runner executable). No machine-specific
absolute font paths. Goldens were regenerated with SDK Roboto;
regenerate with `flutter test --update-goldens
test/screenshots_test.dart` after intentional UI changes.

## Results (exact summary lines)

- `flutter analyze` (union, after QA fixes): `No issues found!`
- `flutter test` (union, after QA fixes):
  `00:32 +99: All tests passed!` → **99 passed / 0 failed**
- `flutter test` (baseline main `a2d9204`):
  `00:36 +65 -20: Some tests failed.` → **65 passed / 20 failed**
- `web-admin npm run build`: passed (`tsc -b && vite build`).
- Emulator: `RESULT: 134 passed, 0 failed, 134 total` (rules) and
  `RESULT: 15 passed, 0 failed, 15 total` (locality), 0
  expression-limit errors.

## The 20 baseline failures — all fixed on this branch

The 20 failures on baseline `a2d9204` (identical list on the union
before QA fixes, verified by diffing `[E]` failure-name lists) are
**fixed here**, hence 99/0:

Screenshot goldens (18, now tracked in `test/goldens/`):
`01-splash`, `02-sign-in`, `03-citizen-home`, `04-dashcam-live`,
`05-photo-ai-review`, `06-my-reports`, `07-report-details`,
`08-employee-tasks`, `09-task-details`, `10-camera-permission`,
`11-location-permission`, `12-permission-recovery`,
`13-waiting-gps`, `14-offline-ready`, `15-live-offline`,
`16-dashcam-error`, `17-no-detection`, `18-reports-empty`
(all in `test/screenshots_test.dart`).

Functional (2):
- `citizen verifies an awaiting-verification report`
  (`test/reports_test.dart`) — fixed with `ensureVisible` before
  tapping the off-screen Verify button.
- `granted permissions continue dashcam setup`
  (`test/merged_flow_test.dart`) — expectation updated to the
  honest "Dashcam preview" state.

## Still open before merge/publish

- CI (GitHub Actions) unverified for this branch — no runs exist.
- Live-rules export/diff, aggregate compatibility check,
  owner approval, and rollback plan per `MIGRATION_PLAN.md`.
- Merge to main and live-rules publish remain on hold pending
  fresh review.
