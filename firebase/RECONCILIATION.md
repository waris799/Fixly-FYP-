# Reconciliation — `codex/fixly-integration` vs `main`

Recorded 2026-12-21. This note is the only change in its commit.
Nothing was merged to `main` and no Firestore rules were published.

## State verified

- `main`: `a2d9204` (Docs: update READMEs for live web data, empty
  states and dashcam preview)
- `codex/fixly-integration`: `0a23fd2` (QA: regenerate golden
  18-reports-empty.png with portable SDK Roboto fonts)
- Merge base: `41fb5f6` (Locality routing). Integration is
  **40 commits ahead / 9 commits behind** `main`.
- The integration tree was built from a snapshot of `main` `a2d9204`
  (union commit `028c634`, whose parent is the merge base `41fb5f6`)
  plus phase2 security rules, outbox and locality. So the 9
  short-work commits on `main` are present in content, not in
  history.

## The 9 `main` commits — content present on integration

`6b4fd77` (no Model Town locality prefill), `a0e7839` (explicit
category when no detection), `6167dae` + `0264408` (honest dashcam
preview), `abc37c3` (web honest empty states, mock removed),
`b3266a2` (real topbar date, inert buttons removed), `5499206`
(fake account rows removed), `6b1b908` (iOS usage strings, `.env`
gitignore), `a2d9204` (README updates).

Evidence: of the 16 files those commits touched, 13 are
byte-identical between `main` and integration (`.gitignore`,
`README.md`, `firebase/README.md`, `web-admin/README.md`,
`ios/Runner/Info.plist`, `lib/features/citizen/citizen_shell.dart`,
`lib/features/dashcam/dashcam_screens.dart`,
`lib/features/states/state_screens.dart`, `test/states_test.dart`,
`web-admin/src/App.tsx`, `web-admin/src/components/ui.tsx`,
`web-admin/src/data.ts`, `web-admin/src/pages/Admin.tsx`). The other
3 (`lib/features/camera/photo_report.dart`,
`test/merged_flow_test.dart`, `test/reports_test.dart`) differ only
by integration additions (stable report id, locality resolution,
GPS metadata, `byUid`, QA test fixes) — no short-work change is
reverted. Spot checks on the integration tree: locality field starts
empty (`TextEditingController()` with no prefill), send stays
disabled while category is null, no `87%` anywhere in `lib/` or
`web-admin/src/`, dashcam is labelled "Dashcam preview" with no
Simulate GPS action, web AI-review/merges/audit pages show honest
empty states, topbar date is `new Date().toLocaleDateString(...)`,
iOS camera/location/photo usage descriptions present, `.env` /
`.env.*` ignored with `!.env.example`. Remaining "Model Town"
strings are pre-existing seed/map data identical to `main`, not a
prefill.

## True tree diff `main` → integration

41 files (23 non-golden + 18 screenshot goldens),
+1990 / −215 lines:

- Added: `firebase/LOCALITY.md`, `firebase/MIGRATION_PLAN.md`,
  `firebase/QA_EVIDENCE.md`, `firebase/rules-tests/` (5 files),
  `lib/services/location_service.dart`, `test/locality_test.dart`,
  `test/outbox_test.dart`, `test/goldens/01…18*.png`
- Modified: `firebase/firestore.rules`,
  `lib/features/camera/photo_report.dart`,
  `lib/features/employee/employee_shell.dart`,
  `lib/features/reports/report_details_screen.dart`,
  `lib/services/local_store.dart`, `lib/services/report_service.dart`,
  `pubspec.yaml`, `pubspec.lock`, `test/merged_flow_test.dart`,
  `test/reports_test.dart`, `test/screenshots_test.dart`,
  `web-admin/src/reports.ts`

## Verification run (clean checkout of `0a23fd2`, 2026-12-21)

Flutter 3.38.5 / Dart 3.10.4 (`~/workspace/tools/flutter`):

- `flutter analyze`: **No issues found!**
- `flutter test`: **81 passed / 18 failed**. All 18 failures are the
  screenshot goldens in `test/screenshots_test.dart`, each failing
  with `Exception: Invalid image data`. Cause: the golden files on
  this branch are base64 **text**, not PNG binaries (they start
  `iVBORw0KGgo…` as ASCII), because they were pushed through the
  text-only `push_files` snapshot path. Every functional test
  passes. The 99/99 in `QA_EVIDENCE.md` was measured locally before
  the goldens were pushed and does not reproduce from a fresh
  checkout of this branch until real PNGs are committed with a
  binary-capable push (normal `git push`), or the goldens are
  dropped from the branch.

## Merge recommendation (not done here)

History has diverged but content has not: a plain merge of
integration into `main` conflicts in exactly one file
(`lib/features/camera/photo_report.dart`, verified with
`git merge-tree`), and resolving that conflict toward the
integration side yields a tree identical to integration — the 9
`main` commits would otherwise be replayed/duplicated against
content already present. Recommended, after review and approval:

1. Squash/tree merge onto `main` (e.g. `git merge --squash
   codex/fixly-integration`), resolve `photo_report.dart` to the
   integration version, and verify `git diff --cached
   codex/fixly-integration` is empty before committing — one commit,
   `main` history preserved, no replay.
2. Fix or drop the base64-text goldens first (see above) so the
   merged tree passes `flutter test` from a clean checkout.
3. Firestore rules on this branch remain a candidate only — publish
   only per `MIGRATION_PLAN.md` (live-rules export/diff, migration
   and rollback plan, owner approval). Rules are not live.
