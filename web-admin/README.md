# Fixly Web Admin

Department and system-administration dashboards for Fixly, the AI-powered
civic issue detection, deduplication, and routing platform for Punjab.
Built with React + TypeScript + Vite, matching the project wireframe dashboards (screens web-01 … web-23).

## Run it

```bash
cd web-admin
npm install
npm run dev
```

Then open the URL Vite prints (usually http://localhost:5173) and sign in
with a dashboard account (see below).

Production build:

```bash
npm run build
npm run preview
```

## Firebase

Connected to Firebase project **fixly-691c0** (Spark/free plan only — never
Blaze; no Cloud Storage, no Cloud Functions). Configuration is in
`src/firebase.ts`, which exports `auth` (Firebase Authentication) and `db`
(Cloud Firestore).

Sign-in is real email/password authentication. After sign-in the app reads
the account's Firestore `users/{uid}` document and routes by its `role`:

- `admin` → administration workspace
- `officer` / `employee` → department workspace
- `citizen`, or no `users/{uid}` document → signed back out with
  "This account does not have dashboard access"

The session persists: reloading while signed in with a valid role goes
straight to the workspace. Sign out in the sidebar ends the Firebase
session.

### Accounts

There is no public sign-up. Dashboard accounts are created by the
administrator in the Firebase console (Authentication → Add user, then a
matching `users/{uid}` document with `name`, `email`, `role`, and
`department` for officers/employees). Full steps, including first-admin
bootstrap and deploying the security rules, are in
[`../firebase/README.md`](../firebase/README.md).

### Local emulators

To develop against local Auth/Firestore emulators instead of the live
project, from the repo root:

```bash
firebase emulators:start --only auth,firestore
```

then run the web app with:

```bash
VITE_FIREBASE_EMULATORS=true npm run dev
```

## Structure

```text
web-admin/
├── index.html
├── src/
│   ├── main.tsx            Entry point
│   ├── App.tsx             Auth session + routing between workspaces/pages
│   ├── firebase.ts         Firebase config; exports auth + db, role helpers
│   ├── data.ts             Shared routing types only (no mock data)
│   ├── reports.ts          Live Firestore reports
│   ├── staff.ts            Live staff accounts
│   ├── routing.ts          Live locality routing rules
│   ├── styles.css          Design system (dark green / lime / paper)
│   ├── components/         Sidebar, MetricCard, DataTable, StatusPill,
│   │                       Chart (SVG), MapPanel (SVG placeholder), ui helpers
│   └── pages/
│       ├── SignIn.tsx      Firebase email/password sign-in
│       ├── Department.tsx  Overview, reports, details, assignment,
│       │                   maintenance map, employees, repair verification
│       └── Admin.tsx       Overview, departments, staff & access, locality
│                           routing, complaints/escalations and analytics
│                           (live); AI review, merge history and audit log
│                           (honest empty states — not connected yet)
```

## Status

Firebase Auth + Firestore are wired for sign-in, role-based workspace
routing, live reports (`src/reports.ts` — department-scoped for officers/
employees, all reports for admin), live staff accounts (`src/staff.ts` —
create/edit/disable from the admin panel), and live admin overview,
departments, locality routing (`src/routing.ts`), complaints/escalations
and analytics, all computed from Firestore data. AI review, merge history
and the audit log are not connected yet and show honest empty states —
there is no mock data. Real maps and evidence photos land with the next
backend steps; the map and evidence images are SVG/CSS placeholders — no
external map, chart, or font dependencies.
