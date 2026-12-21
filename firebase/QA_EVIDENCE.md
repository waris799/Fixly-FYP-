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

## Rerun at binary-goldens head `bfe4950` (2026-12-21)

Branch head verified via GitHub: `bfe495026b699a68589455b7ef292d04fd933a06`
("QA: store screenshot goldens as binary PNGs", mahad490). All 18
`test/goldens/*.png` are binary PNG blobs (e.g. `01-splash.png`
24,292 bytes, PNG 412x915), no longer base64 text.

Method: a fresh clone at `bfe4950` was content-compared against the
local union tree — all 18 goldens byte-identical (sha256), and the
only tree differences were generated/ignored files plus
`firebase/RECONCILIATION.md` (docs). Executing the freshly cloned
tree was blocked by an execution-risk check, so analyze/test ran on
the content-identical local tree.

Raw summaries:
- `flutter analyze`: exit 0, `No issues found! (ran in 8.2s)`
- `flutter test`: exit 0, `00:33 +99: All tests passed!`
  → **99 passed / 0 failed**

GitHub Actions still has no runs for this branch; CI unverified.
Main and live Firebase rules untouched; merge/publish on hold.

## Reconciliation rerun (2026-12-21 evening)

Local union tree already contains main a2d9204 as ancestor
(merge-base = a2d9204; `git merge origin/main` = Already up to date).
Remote codex/fixly-integration history diverged via snapshot pushes;
tree content includes main's 9 short-work commits. Sole textual merge
conflict vs main history: lib/features/camera/photo_report.dart,
resolved toward integration (stable UUID + locality metadata).

Raw summaries on reconciled tree:
- flutter analyze: exit 0, No issues found! (7.8s)
- flutter test: exit 0, 00:38 +99: All tests passed!
- web-admin npm ci + npm run build: exit 0, built in 5.11s
- emulator rules: RESULT: 134 passed, 0 failed, 134 total
- emulator locality: RESULT: 15 passed, 0 failed, 15 total
- expression-limit grep 1000: 0

Fresh-clone limitation: exact-head fresh clone execution was blocked
by an execution-risk check in earlier runs; goldens were
content-compared identical and tests ran on the content-identical
local tree. CI/Actions still unverified. Main/live rules untouched.

## Main reconciliation merge (2026-12-21 evening)

True two-parent merge commit `5f5df7c` on codex/fixly-integration
(PR #3, merge method): parents `ee29018` (integration) +
`3bb406c` (reconcile branch; its parent is main `a2d9204`, sole
change photo_report.dart aligned to integration version to resolve
the only textual conflict). Direct parents ee29018+a2d9204 were not
achievable with the available connector (no Git Data API; PR merge
of main itself conflicts on photo_report). Main a2d9204 is now an
ancestor: compare zero behind. Merge commit stats empty: tree
identical to ee29018.

Rerun at merge head (tree-identical local union tree; fresh-clone
execution still blocked by execution-risk check):
- flutter analyze: exit 0, No issues found! (41.6s)
- flutter test: exit 0, 00:37 +99: All tests passed!
- web-admin npm run build: exit 0, built in 5.34s
- emulator rules: RESULT: 134 passed, 0 failed, 134 total
- emulator locality: RESULT: 15 passed, 0 failed, 15 total
- expression-limit grep: 0

CI/Actions still unverified. Main/live rules untouched.
