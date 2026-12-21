# Fixly Firebase

Firebase project: **fixly-691c0**

## Spark plan only — never Blaze

This project stays on the free **Spark** plan. Never upgrade to the Blaze
(pay-as-you-go) plan, and never enable anything that requires it. Only two
Firebase services are used:

- **Firebase Authentication** (email/password)
- **Cloud Firestore**

**Cloud Storage and Cloud Functions are not used** (both effectively require
Blaze for this project). Evidence photos and any server-side logic must be
handled without them — locally or in the clients — unless this decision is
explicitly revisited.

## Console access needed (one-time setup)

Publishing rules and creating the first admin need access to the
**fixly-691c0** project in the
[Firebase console](https://console.firebase.google.com/) (project Owner or
Editor), or a Firebase CLI login with the same access. Before first use,
the project owner should check:

1. **Authentication → Sign-in method**: the **Email/Password** provider is
   enabled (the web and mobile apps sign in with email/password).
2. **Firestore Database** exists (production mode; the rules in this folder
   are then published over the defaults — see "Deploying the security
   rules" below).
3. The **first admin** account is bootstrapped in the console (see below);
   after that, all staff accounts are created in the admin web panel.

Until the rules here are published, the live project keeps whatever rules
it already has — do not assume the access model below is enforced yet.

> **Rules changed (security hardening, Dec 2026):** report creation now
> validates every field (status pinned to `submitted`, category routed to
> its department, capped strings, in-range GPS, SHA-256 `photoHash`),
> staff updates are limited to status/assignment/history with a
> transition allowlist and officer-only assignment, and citizen profiles
> must use the auth account's email. **These rules must be republished in
> the fixly-691c0 console** (Firestore → Rules → paste
> `firebase/firestore.rules` → Publish) before they protect the live
> project. Do not assume the repo rules are the live rules: check the
> deployed rules version in the console first, test changes against the
> local emulators, and only then publish.

## Files

| File | Purpose |
| --- | --- |
| `firebase/firestore.rules` | Firestore security rules (roles, departments) |
| `firebase/firestore.indexes.json` | Firestore indexes (none yet) |
| `firebase.json` (repo root) | Rules/indexes paths + emulator ports |
| `.firebaserc` (repo root) | Default project: `fixly-691c0` |

The web app's Firebase config lives in `web-admin/src/firebase.ts`. That config
(apiKey, appId, …) is public by design for web apps; access is controlled by
Authentication plus the security rules, not by hiding the config.

## Data model

### `users/{uid}`

One document per account, document ID = the Firebase Auth UID:

| Field | Type | Notes |
| --- | --- | --- |
| `name` | string | Display name |
| `email` | string | Same email as the Auth account |
| `role` | string | `admin`, `officer`, `employee`, `citizen`, or `disabled` (access revoked by admin; sign-in rejected) |
| `department` | string | Required for `officer`/`employee` (e.g. `Roads`); omit for `admin`/`citizen`. Must match the `department` value on reports exactly. |
| `createdAt` | timestamp | When the account was created |

Roles decide access:

- `admin` → web administration workspace; full read/write on reports;
  only role that can create/update/delete `users` documents.
- `officer` / `employee` → web department workspace; read/update reports
  whose `department` matches their own.
- `citizen` → mobile app only; creates reports with `citizenId` = own UID
  and reads own reports. No dashboard access.

### `routingRules/{ruleId}`

Locality routing rules managed by the admin in the web panel:
`locality`, `category`, `department`, `priority`
(`High`/`Normal`/`Low`), `active`, `createdAt`. Any signed-in user may
read them (the mobile app checks them before submitting); only admins
may write them. Reports routed by a rule carry `routingRuleId` and
`routingPriority`; reports with no matching rule fall back to the fixed
category → department mapping. This collection and its rules only take
effect once the repo rules are published (see the note above).

### `reports/{reportId}`

Civic issue reports. The rules rely on two fields: `citizenId` (the
reporting citizen's UID) and `department` (the department the report is
routed to). Other fields (category, GPS, status, …) are added by the apps.

## Creating accounts (administrator)

There is no public sign-up for dashboard accounts. Citizens self-register
in the mobile app (`role: citizen`); every staff account is created by the
administrator.

### Staff accounts — in the admin web panel (normal way)

Sign in to the web dashboard as admin → **Staff & access → Create staff
account**: enter name, email, role (`officer` = web department workspace,
`employee` = mobile app), department, and a temporary password. The panel
creates the Firebase Auth login (via a secondary Firebase app instance, so
the admin stays signed in — this works on Spark, no Cloud Functions) and
writes the matching `users/{uid}` profile. Give the person their email +
temporary password; they change it via **Forgot password** on the sign-in
page (web) or password reset in the mobile app.

The same page lists all real staff accounts live from Firestore. Clicking a
staff member opens **Edit access**, where the admin can change
role/department or **disable** access (sets `role: disabled`, which blocks
sign-in; re-enabling restores it). The Firebase Auth login itself cannot be
deleted from the web panel — use the Firebase console for that.

### First admin (bootstrap) — Firebase console, one time only

The rules only let an existing admin write `users` documents, so the very
first admin cannot be created from the app. Create it in the
[Firebase console](https://console.firebase.google.com/) for project
`fixly-691c0` — console access bypasses the security rules:

1. **Authentication → Users → Add user**: enter the email and a temporary
   password, then create the user.
2. Copy the new user's **UID** from the users table.
3. **Firestore Database → Data → Start collection** (first time) or open the
   `users` collection → **Add document**.
4. Set the **Document ID** to the copied UID (not auto-ID).
5. Add the fields from the table above: `name`, `email`, `role: admin`,
   and `createdAt` (timestamp). No `department` field for admins.
6. Save, then sign in to the web dashboard as that admin and create all
   other staff accounts from **Staff & access** as above.

## Deploying the security rules

With the [Firebase CLI](https://firebase.google.com/docs/cli) installed and
logged in (`firebase login`), from the repo root:

```bash
firebase deploy --only firestore:rules
```

(`.firebaserc` already selects `fixly-691c0`; add `--project fixly-691c0`
to be explicit.)

Alternatively, paste the contents of `firebase/firestore.rules` into
**Firestore Database → Rules** in the Firebase console and click Publish.

## Local emulators

For local development without touching the live project, run the Auth and
Firestore emulators from the repo root:

```bash
firebase emulators:start --only auth,firestore
```

- Auth emulator: `http://127.0.0.1:9099`
- Firestore emulator: `http://127.0.0.1:8080`
- Emulator UI: enabled (URL printed on startup, usually
  `http://127.0.0.1:4000`)

Then point the web app at them:

```bash
cd web-admin
VITE_FIREBASE_EMULATORS=true npm run dev
```

Create test accounts in the emulator UI (Authentication → Add user, then a
matching `users/{uid}` document in the Firestore emulator) the same way as
in the console steps above. Emulator data is local only and disappears when
the emulators stop (unless exported with `--export-on-exit`).
