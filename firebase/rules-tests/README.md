# Firestore rules tests

Emulator tests for `../firestore.rules` (phase 2 candidate):
the 112-case matrix from the 2026-12-21 phase-2 audit
(28 allow / 84 deny) plus extra phase-2 cases.

## Run

Needs a Firestore emulator and Java 17+ for the emulator jar.
Pinned toolchain (proven in this repo's sandbox):
`firebase-tools` 13.35.1, `@firebase/rules-unit-testing` 6.0.0,
`firebase` 13.5.1, emulator jar `cloud-firestore-emulator-v1.19.8.jar`.

```sh
cd firebase/rules-tests
npm install
# terminal 1: emulator (bind ::1; localhost resolves to it)
java -jar cloud-firestore-emulator-v1.19.8.jar \
  --host ::1 --port 18085 --project_id fixly-rules-test
# terminal 2:
NO_PROXY=localhost FIRESTORE_EMULATOR_HOST=localhost:18085 npm test
```

Expected: `RESULT: 135 passed, 0 failed, 135 total` for
`rules.test.mjs`, then `RESULT: 28 passed, 0 failed, 28 total`
for `locality.test.mjs` (`npm test` runs both against the union
rules; use the same emulator/project for both), with no
"maximum of 1000 expressions" errors in the output (a deny case
passing only because evaluation blew the expression limit is a bug,
not a pass — grep the output for `1000`).

Absent-doc get: signed-in users may `get` a non-existent report
(outbox create-if-absent/reconcile); unauthenticated absent get is
denied, existing other-citizen reports stay denied, and list stays
scoped. Residual: this is an existence oracle — a signed-in user
probing a guessed report ID can distinguish absent (allowed, empty)
from existing-but-not-theirs (denied). Report IDs are unguessable
UUIDs, so risk is accepted; do not use sequential/predictable IDs.

## Locality suite

# Locality rules tests
```sh
java -jar cloud-firestore-emulator-v1.19.8.jar --host ::1 --port 18085 --project_id fixly-locality-test
NO_PROXY=localhost FIRESTORE_EMULATOR_HOST=localhost:18085 npm test
```
Expected: `RESULT: 28 passed, 0 failed, 28 total`.
Covers locality metadata allowlist/consistency plus T-25 area-first routing CREATE checks (area-first/canonical allow, street-first/double-whitespace deny, category fallback, 200/201-char locality, blank/leading-comma (incl. double/spaced) locality deny, admin leading-empty routing-rule deny in rules suite, legacy double-space rule routed deny); full matrix on phase2-security-rules.
