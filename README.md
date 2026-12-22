# Fixly — AI-Powered Civic Issue Detection, Deduplication & Routing for Punjab

Fixly lets citizens report civic issues (potholes, sanitation, street
lighting, water & sewerage, …) from a mobile app — including live-camera
AI detection — deduplicates and routes them to the responsible department,
and lets department staff and system administrators manage them from mobile and web
dashboards until citizen-verified closure.

## Repository structure

```text
lib/            Flutter mobile app (citizen + field employee + department officer)
web-admin/      React + TypeScript + Vite web dashboards
                (department workspace + system admin workspace)
firebase/       Firestore security rules, indexes, and the Firebase guide
firebase.json   Firestore rules/indexes paths + emulator ports
.firebaserc     Default Firebase project: fixly-691c0
android/ ios/ … Flutter platform folders
test/           Flutter tests
```

## Firebase project

**fixly-691c0**, free **Spark** plan only — never Blaze. Only Firebase
Authentication (email/password) and Cloud Firestore are used; no Cloud
Storage, no Cloud Functions. The mobile config is in
`lib/firebase_options.dart` and the web config in
`web-admin/src/firebase.ts` (web config is public by design; access is
controlled by Authentication plus the Firestore rules).

Full setup — console-access checks, enabling Email/Password sign-in,
publishing the security rules, first-admin bootstrap, account creation,
and local emulators — is in [`firebase/README.md`](firebase/README.md)
(see also [`FIREBASE_INTEGRATION.md`](FIREBASE_INTEGRATION.md)).

## Run the mobile app

Prerequisites: Flutter stable SDK (Dart 3.4+), Android Studio with an
emulator or a physical Android device.

The on-device detection model is not committed to git. Download it
from the `model-v1` GitHub release, rename it, and verify the hash
before building (CI does exactly this):

```bash
mkdir -p assets/models
curl -fL "https://github.com/waris799/Fixly-FYP-/releases/download/model-v1/best.tflite" \
  -o assets/models/fixly_merged.tflite
echo "196d73ebf9923e9a66ab45521314a35583f2a6ede0980a177a9e22f00ec9b284  assets/models/fixly_merged.tflite" | sha256sum -c -
```

```bash
flutter pub get
flutter analyze
flutter test
flutter run
```

## Run the web dashboards

Prerequisites: Node.js 20+ and npm.

```bash
cd web-admin
npm install
npm run dev        # http://localhost:5173
npm run build      # production build (tsc + vite)
npm run preview
```

Sign in with a dashboard account (below). For local development against
the Firebase emulators (Auth on 9099, Firestore on 8080) instead of the
live project, see `firebase/README.md`.

## Roles and account creation

Every account has a Firestore `users/{uid}` profile whose `role` decides
access:

| Role | Access |
| --- | --- |
| `admin` | Web administration workspace; manages staff accounts |
| `officer` | Web/mobile department workspace (own department's reports) |
| `employee` | Mobile field-employee app (own department's tasks) |
| `citizen` | Mobile app only; creates and tracks own reports |
| `disabled` | Access revoked by the admin; sign-in is rejected |

Citizens self-register in the mobile app. There is no public sign-up for
staff: the administrator creates officer/employee accounts in the web
panel (**Staff & access → Create staff account**), and can edit or disable
them there. The very first admin is created once in the Firebase console
— step-by-step in `firebase/README.md`.

## Status

- **Web (`web-admin/`)**: real Firebase Auth sign-in with role-based
  routing, live Firestore reports (department-scoped for officers/
  employees, all reports for admin), live staff management
  (create/edit/disable), and live admin overview, departments, locality
  routing, complaints/escalations and analytics. AI review, merge
  history and the audit log are not connected yet and show honest empty
  states (no mock data); real maps and evidence photos come with the
  next backend steps.
- **Mobile (`lib/`)**: Flutter citizen/field-employee/department-officer app — splash,
  role-based sign-in (citizen self-signup + Google sign-in; staff
  log in only), complete citizen/employee interfaces, real camera +
  gallery capture with GPS coordinates, live Firestore reports
  (submit → auto-route → assign → repair proof → citizen verify/reopen),
  and an offline submission queue. Configured for fixly-691c0.
  On-device AI detection (merged pothole/garbage/sewage YOLOv8
  model, downloaded from the `model-v1` release — see above) runs
  live in the camera and the dashcam session: while driving it
  auto-captures detections with GPS into the offline queue
  (cooldown/dedup so one issue queues once), and the stop summary
  lists each capture's classification, confidence and report id
  for review/discard before sending. Photo reports get a real
  AI-suggested category the citizen confirms or changes; when the
  model cannot run, the app says so and falls back to manual
  selection — detections are never simulated.
  Department officers select Employee → Department officer at sign-in,
  then see their own department’s live reports, status counts, report
  history, active employees, assignments and repair review actions.
  Officer writes reuse the existing Firestore rules and require a live
  connection; production rules publication and device testing remain
  required before release.
- **Backend rules**: `firebase/firestore.rules` defines the role/
  department access model. It takes effect once published by someone with
  console/CLI access to fixly-691c0 (see `firebase/README.md`); until
  then the live project keeps its existing rules.
