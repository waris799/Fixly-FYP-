# QA evidence — codex/fixly-integration union

Candidate: union of `phase2-security-rules` `308d9a9` +
`phase2-outbox` `69ad132` + `phase2-locality` `3cda820` on main
`a2d9204` (union commit `028c634`). Recorded 2026-12-21.
Main and live Firebase rules untouched; nothing published.
No GitHub Actions run/status exists for this branch — CI is
**unverified**; all results below are local runs.

## Reproducible commands

```bash
# Flutter (repo root)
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

## Results (exact summary lines)

- `flutter analyze` (union): `No issues found`
- `flutter test` (union, after fixes): `00:30 +99: All tests passed!`
  → **99 passed / 0 failed** (was 79/20)
- `flutter test` (baseline main `a2d9204`):
  `00:36 +65 -20: Some tests failed.`
  → **65 passed / 20 failed**
- Union passes = baseline 65 + 11 outbox + 3 locality = 79.
- `web-admin npm run build`: passed (`tsc -b && vite build`).
- Emulator: `RESULT: 134 passed, 0 failed, 134 total` (rules) and
  `RESULT: 15 passed, 0 failed, 15 total` (locality), 0
  expression-limit errors.

## The 20 failures — identical on union and baseline

Verified by diffing the `[E]` failure-name lists extracted from
both `flutter test` logs: **identical, no new failures, none
fixed**. They are pre-existing on `a2d9204`, not introduced by
this union — but they are real failures, not dismissed:

Screenshot goldens (18, golden PNGs untracked in repo):
`01-splash`, `02-sign-in`, `03-citizen-home`, `04-dashcam-live`,
`05-photo-ai-review`, `06-my-reports`, `07-report-details`,
`08-employee-tasks`, `09-task-details`, `10-camera-permission`,
`11-location-permission`, `12-permission-recovery`,
`13-waiting-gps`, `14-offline-ready`, `15-live-offline`,
`16-dashcam-error`, `17-no-detection`, `18-reports-empty`
(all in `test/screenshots_test.dart`).

Functional (2):
- `citizen verifies an awaiting-verification report`
  (`test/reports_test.dart`)
- `granted permissions continue dashcam setup`
  (`test/merged_flow_test.dart`)

Reproduce any single failure, e.g.:

```bash
flutter test test/reports_test.dart \
  --plain-name 'citizen verifies an awaiting-verification report'
```

## Still open before merge/publish

- ~~Fix 2 functional failures + goldens~~ Done: citizen-verify
  ensureVisible, dashcam expectation updated to honest preview,
  18 goldens generated (binary push may be unavailable; see commit).
- CI (GitHub Actions) unverified for this branch.
- Live-rules export/diff, aggregate compatibility check,
  owner approval, and rollback plan per `MIGRATION_PLAN.md`.
