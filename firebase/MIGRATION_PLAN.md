# Phase 2 Firestore rules — migration plan

Status: **candidate only. Do NOT publish without explicit approval.**
Branch `phase2-security-rules`; rules in `firebase/firestore.rules`,
emulator tests in `firebase/rules-tests/` (130 cases, all passing
against the Firestore emulator — see that folder's README).

## Why this cannot just be published

1. **Live rules ≠ repo rules.** Read-only inspection on 2026-12-21
   found the rules actually deployed in `fixly-691c0` (published
   Dec 19, 11:47 AM) are the old customer/worker schema with no
   `routingRules` support — neither the hardened repo rules
   (`7e7d1ac` / `41fb5f6`) nor this phase-2 candidate. Publishing
   this file is therefore a jump of two generations, not one.
   Before publishing, re-export the currently deployed rules from
   the Firebase console and diff them against this candidate so
   nothing the live apps depend on is silently dropped.
2. **`byUid` client change is required first (mobile + web).**
   Phase-2 rules require every new history entry to carry
   `byUid == request.auth.uid`. Current clients send only
   `{status, at, by, note}`:
   - Mobile: `buildHistoryEntry` in `lib/services/report_service.dart`
     (used for report creation and `updateStatus`).
   - Web: `historyEntry` in `web-admin/src/reports.ts` (assign /
     verify / reopen writes).
   Until both send `byUid`, publishing these rules breaks **every**
   report creation and status update. The client change is
   backward-compatible (old rules ignore the extra key — verify
   against the exported live rules, item 1), so ship clients first,
   then rules.
3. **Employee access narrows.** Employees go from department-wide
   report read/update to assigned-only
   (`assignedEmployeeId == uid`). Confirm the mobile employee task
   list already queries `assignedEmployeeId == uid` (it does:
   `watchEmployeeTasks`) and that no screen expects an employee to
   open an unassigned or colleague's report.
4. **Officer transitions narrow.** Officers can no longer start work
   or submit for verification (employee transitions); they assign /
   reassign / verify / reopen only. Confirm the web department page
   does not offer officer start/submit actions that would now fail.
5. **Inactive routing rules become admin-only reads.** Non-admins
   can read only `active == true` rules (mobile already queries
   `active == true`); the admin page lists all rules as admin.
6. **History cap.** Updates are denied once a report's history
   exceeds 20 entries (unrolled prefix check / expression limit).
   At ~4 entries per reopen cycle that is roughly 4 reopen cycles;
   decide whether that is acceptable or needs a data-model change
   (e.g. history subcollection) before publishing.

## Pre-publish checklist

- [ ] Export live rules from console; diff vs this candidate;
      confirm no live-only collection/field access is lost.
- [ ] Ship `byUid` in mobile `buildHistoryEntry` and web
      `historyEntry`; verify on the old live rules first.
- [ ] **Aggregate compatibility check:** run read-only aggregates
      over live `users` / `reports` / `routingRules` and confirm
      existing documents satisfy the new invariants, at minimum:
      - every officer/employee profile has a valid `department`;
        citizens/admins have none; roles are in the known set;
        any `status` field is `active`/`disabled`;
      - every report's `assignedEmployeeId` (when set) points to an
        active employee of the report's department whose profile
        `name` equals `assignedEmployeeName`;
      - report statuses are in the known lifecycle set and history
        lengths are ≤ 20;
      - routing rules match the validated shape.
      Fix or explicitly grandfather any violations (legacy history
      entries without `byUid` are fine — only the appended entry is
      checked — but a legacy entry can never be edited afterwards).
- [ ] Re-run `firebase/rules-tests/` against the exact file to be
      published; record the result.
- [ ] Accept absent-doc get existence-oracle residual: signed-in
      users may get a non-existent report (outbox reconcile), so a
      guessed ID distinguishes absent from existing-not-theirs.
      Mitigated by unguessable UUID report IDs; never use
      sequential/predictable IDs.
- [ ] Explicit approval to publish (named approver + date).

## Publish + rollback

- Publish via Firebase console (Firestore → Rules) or
  `firebase deploy --only firestore:rules`, keeping the exported
  previous ruleset saved alongside the approval record.
- Smoke-test immediately after publishing with one account per
  role: citizen create + verify, officer assign, employee start +
  submit, admin list/routing-rule edit, disabled account blocked.
- **Rollback:** re-publish the saved previous ruleset in the
  console (takes effect within about a minute). Client `byUid`
  writes are harmless under the old rules, so no client rollback is
  needed. If smoke tests fail, roll back first, debug second.
- Spark plan only: no Blaze, no Cloud Functions involved.
