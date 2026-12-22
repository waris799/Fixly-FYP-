# Firestore authorization acceptance suite

This is a test-only change targeting Fixly's intended role isolation, assignment
eligibility, citizen verification and audit-history integrity. It uses synthetic
fixtures and never contacts the live Firebase project.

## Run

Requirements: Node.js 22 or 24, npm, Java 21, and the ability to download the
Firestore emulator on the first run.

From repository root:

```sh
cd firebase
npm ci
npm run test:emulator
```

The script starts a local Firestore emulator explicitly configured for
`demo-fixly-rules`, localhost port 8180, then runs the Node test suite. It does
not require Google/Firebase credentials. The test runner rejects other emulator
hosts and uses an isolated demo project. Its setup resets this demo data between
cases. Do not run it against any existing developer data.

## Interpreting results

The assertions describe desired security behavior rather than redefining current
behavior as acceptable. On main at the audit baseline, several cases are
expected to fail (e.g. cross-assignee employee access, arbitrary assignment,
and history rewriting). Those failures are the evidence for remediation.

Baseline execution against main commit `41fb5f6a29160eb630ff330339093f43388a22de` on Java 21 and Node 24: **44 tests, 20 passed, 24 failed, none skipped**. The current Flutter assignee-only query was denied, and 23 unsafe negative assertions unexpectedly succeeded. This is an intentionally red baseline, not a deployable security state.
Never weaken the assertions merely to obtain a green suite.

The seed fixtures match the existing Firestore schema, including
`admin|officer|employee|citizen|disabled`, current status values and
`history[].by` strings. If the rules/client are migrated to immutable actor-UID
event records, update the fixture and client request shape in concert, keeping
the same security expectations.

The employee list positive test uses both assignee UID and department so it
works with either sensible policy (assignee-only or assignee plus department).
Check that the production Flutter query shape also matches the chosen rule.
Proof storage, routing/dedup semantics, device latency, authentication providers,
and production-schema migration are outside this test-only suite.

Passing these tests does NOT grant permission to deploy or prove that the live
project is on the same rules. Require separate schema migration, rollback,
review, and explicit authorization before publishing.
