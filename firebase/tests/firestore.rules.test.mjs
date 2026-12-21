/**
 * Fixly Firestore security acceptance tests. Synthetic fixtures only.
 *
 * Tests intentionally assert intended authorization, NOT current baseline
 * behavior. A failing negative assertion is a security gap, not a flaky test.
 * Keep fixture and client schema changes coordinated with the production rules.
 */
import { readFileSync } from 'node:fs';
import { after, before, beforeEach, test } from 'node:test';
import assert from 'node:assert/strict';
import {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} from '@firebase/rules-unit-testing';
import {
  Timestamp,
  arrayUnion,
  collection,
  doc,
  getDoc,
  getDocs,
  query,
  serverTimestamp,
  setDoc,
  updateDoc,
  where,
} from 'firebase/firestore';

const PROJECT_ID = 'demo-fixly-rules';
const ROADS = 'Roads Department';
const SANITATION = 'Sanitation';
const roles = {
  admin: { role: 'admin', name: 'Test Admin' },
  officer: { role: 'officer', name: 'Roads Officer', department: ROADS },
  otherOfficer: { role: 'officer', name: 'Sanitation Officer', department: SANITATION },
  worker: { role: 'employee', name: 'Roads Worker A', department: ROADS },
  otherWorker: { role: 'employee', name: 'Roads Worker B', department: ROADS },
  otherDeptWorker: { role: 'employee', name: 'Sanitation Worker', department: SANITATION },
  citizen: { role: 'citizen', name: 'Test Citizen A' },
  otherCitizen: { role: 'citizen', name: 'Test Citizen B' },
  disabled: { role: 'disabled', name: 'Disabled Account', department: ROADS },
};
const email = (uid) => `${uid}@example.test`;
const now = () => Timestamp.now();
const past = Timestamp.fromMillis(Date.now() - 60_000);
const actorName = (uid) => roles[uid]?.name ?? uid;
const historyEntry = (status, uid, note = 'Test workflow action', at = now()) =>
  ({ status, at, by: actorName(uid), note });
function report({
  owner = 'citizen', department = ROADS, category = 'Pothole',
  status = 'submitted', assignee = null, locality = 'Test locality',
} = {}) {
  const history = [historyEntry('submitted', owner, 'Submitted', past)];
  if (status !== 'submitted') {
    history.push(historyEntry('assigned', 'officer', 'Assigned', past));
  }
  if (['in_progress', 'awaiting_verification', 'verified'].includes(status)) {
    history.push(historyEntry('in_progress', assignee ?? 'worker', 'Started', past));
  }
  if (['awaiting_verification', 'verified'].includes(status)) {
    history.push(historyEntry('awaiting_verification', assignee ?? 'worker', 'Proof submitted', past));
  }
  return {
    citizenId: owner,
    citizenName: actorName(owner),
    category,
    department,
    locality,
    source: 'manual',
    description: 'Synthetic test report',
    status,
    severity: null,
    assignedEmployeeId: assignee,
    assignedEmployeeName: assignee ? actorName(assignee) : null,
    createdAt: past,
    updatedAt: past,
    history,
    photoUrl: null,
  };
}
const fixtures = () => ({
  assigned: report({ status: 'assigned', assignee: 'worker' }),
  assignedOther: report({ status: 'assigned', assignee: 'otherWorker' }),
  submitted: report(),
  otherDepartment: report({ owner: 'otherCitizen', department: SANITATION, category: 'Garbage', status: 'assigned', assignee: 'otherDeptWorker' }),
  otherCitizen: report({ owner: 'otherCitizen' }),
  awaiting: report({ status: 'awaiting_verification', assignee: 'worker' }),
  started: report({ status: 'in_progress', assignee: 'worker' }),
  disabledOwn: report({ owner: 'disabled', status: 'awaiting_verification', assignee: 'worker' }),
  missingProfileOwn: report({ owner: 'missingProfile', status: 'awaiting_verification', assignee: 'worker' }),
});
let env;
function database(uid) {
  return uid
    ? env.authenticatedContext(uid, { email: email(uid), email_verified: true }).firestore()
    : env.unauthenticatedContext().firestore();
}
const reportRef = (uid, id) => doc(database(uid), 'reports', id);
const profileRef = (uid, profileId) => doc(database(uid), 'users', profileId);
function statusPatch(status, uid, extra = {}) {
  return {
    status,
    updatedAt: serverTimestamp(),
    history: arrayUnion(historyEntry(status, uid)),
    ...extra,
  };
}

before(async () => {
  // Fail closed even if npm test is run without the expected local emulator.
  // Neither the production project nor remotely configured emulator is used.
  const host = process.env.FIRESTORE_EMULATOR_HOST;
  if (!['127.0.0.1:8180', 'localhost:8180'].includes(host)) {
    throw new Error('Run npm run test:emulator (local emulator port 8180 required).');
  }
  env = await initializeTestEnvironment({
    projectId: PROJECT_ID,
    firestore: {
      host: '127.0.0.1',
      port: 8180,
      rules: readFileSync(new URL('../firestore.rules', import.meta.url), 'utf8'),
    },
  });
});
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await Promise.all([
      ...Object.entries(roles).map(([uid, profile]) =>
        setDoc(doc(db, 'users', uid), { ...profile, email: email(uid), createdAt: past })),
      ...Object.entries(fixtures()).map(([id, data]) => setDoc(doc(db, 'reports', id), data)),
    ]);
  });
});
after(async () => {
  if (env) await env.cleanup();
});

// Authentication and role bootstrap.
test('anonymous reports reads and writes are denied', async () => {
  await assertFails(getDoc(reportRef(null, 'assigned')));
  await assertFails(setDoc(reportRef(null, 'anonymous'), report()));
});
test('self-registration with matching email creates citizen profile', async () => {
  await assertSucceeds(setDoc(profileRef('newCitizen', 'newCitizen'), {
    name: 'New Citizen', email: email('newCitizen'), role: 'citizen',
    createdAt: serverTimestamp(),
  }));
});
test('self-registration cannot create admin, officer, employee or mismatched email profiles', async () => {
  for (const role of ['admin', 'officer', 'employee']) {
    await assertFails(setDoc(profileRef('newCitizen', 'newCitizen'), {
      name: 'New Citizen', email: email('newCitizen'), role,
      createdAt: serverTimestamp(),
    }));
  }
  await assertFails(setDoc(profileRef('newCitizen', 'newCitizen'), {
    name: 'New Citizen', email: 'victim@example.test', role: 'citizen',
    createdAt: serverTimestamp(),
  }));
});
test('citizen cannot change their role or create profile for another UID', async () => {
  await assertFails(updateDoc(profileRef('citizen', 'citizen'), { role: 'admin' }));
  await assertFails(setDoc(profileRef('citizen', 'arbitrary'), {
    name: 'Other', email: email('citizen'), role: 'citizen', createdAt: serverTimestamp(),
  }));
});

// Report reads: role boundaries and actual client query shape.
test('citizen reads own report and queries own reports only', async () => {
  await assertSucceeds(getDoc(reportRef('citizen', 'assigned')));
  const db = database('citizen');
  const result = await assertSucceeds(getDocs(query(collection(db, 'reports'),
    where('citizenId', '==', 'citizen'))));
  assert.ok(result.size > 0);
  await assertFails(getDoc(reportRef('citizen', 'otherCitizen')));
  await assertFails(getDocs(collection(db, 'reports')));
});
test('department officer can read own department; no cross-department access', async () => {
  await assertSucceeds(getDoc(reportRef('officer', 'assigned')));
  await assertFails(getDoc(reportRef('officer', 'otherDepartment')));
  const db = database('officer');
  const result = await assertSucceeds(getDocs(query(collection(db, 'reports'),
    where('department', '==', ROADS))));
  assert.ok(result.size > 0);
  await assertFails(getDocs(collection(db, 'reports')));
});
test('employee reads own assigned report', async () => {
  await assertSucceeds(getDoc(reportRef('worker', 'assigned')));
});
test('employee cannot read another employees report even within own department', async () => {
  await assertFails(getDoc(reportRef('worker', 'assignedOther')));
});
test('employee cannot read unassigned same-department reports', async () => {
  await assertFails(getDoc(reportRef('worker', 'submitted')));
});
test('employee cannot read cross-department reports', async () => {
  await assertFails(getDoc(reportRef('worker', 'otherDepartment')));
});
test('employee assigned-task query with same-department constraint is allowed and only returns own tasks', async () => {
  const db = database('worker');
  const result = await assertSucceeds(getDocs(query(collection(db, 'reports'),
    where('assignedEmployeeId', '==', 'worker'),
    where('department', '==', ROADS))));
  assert.ok(result.size > 0);
  assert.ok(result.docs.every((item) => item.data().assignedEmployeeId === 'worker'));
});
// This is the Flutter main watchEmployeeTasks query (assignee only).
// If the client changes to also constrain department, update this test in
// the same commit; the authorized query must match actual production code.
test('existing Flutter employee task query by assignee only is authorized', async () => {
  const db = database('worker');
  const result = await assertSucceeds(getDocs(query(collection(db, 'reports'),
    where('assignedEmployeeId', '==', 'worker'))));
  assert.ok(result.size > 0);
  assert.ok(result.docs.every((item) => item.data().assignedEmployeeId === 'worker'));
});
test('employee cannot list an entire department queue', async () => {
  const db = database('worker');
  await assertFails(getDocs(query(collection(db, 'reports'), where('department', '==', ROADS))));
});
test('admin can read across departments', async () => {
  await assertSucceeds(getDoc(reportRef('admin', 'otherDepartment')));
  await assertSucceeds(getDocs(collection(database('admin'), 'reports')));
});
test('disabled user cannot read even an owned report', async () => {
  await assertFails(getDoc(reportRef('disabled', 'disabledOwn')));
});
test('disabled user cannot close even an owned report', async () => {
  await assertFails(updateDoc(reportRef('disabled', 'disabledOwn'), statusPatch('verified', 'disabled')));
});
test('signed-in account without a valid profile cannot read reports it owns', async () => {
  await assertFails(getDoc(reportRef('missingProfile', 'missingProfileOwn')));
});
test('officer can list same-department employees for assignment', async () => {
  const db = database('officer');
  const result = await assertSucceeds(getDocs(query(collection(db, 'users'),
    where('department', '==', ROADS), where('role', '==', 'employee'))));
  assert.ok(result.docs.every((d) => d.data().role === 'employee'));
  assert.ok(result.size > 0);
});
test('employee cannot list department staff directory', async () => {
  const db = database('worker');
  await assertFails(getDocs(query(collection(db, 'users'), where('department', '==', ROADS))));
});

test('admin can disable an existing employee profile legitimately', async () => {
  await assertSucceeds(updateDoc(profileRef('admin', 'worker'), { role: 'disabled' }));
});
test('admin cannot write invalid role or malformed department into profiles', async () => {
  await assertFails(updateDoc(profileRef('admin', 'worker'), { role: 'unrecognized' }));
  await assertFails(updateDoc(profileRef('admin', 'worker'), { department: ['Not a department'] }));
});

// Create constraints.
test('citizen can submit a valid own report', async () => {
  const submitted = report();
  await assertSucceeds(setDoc(reportRef('citizen', 'newReport'), submitted));
});
test('citizen cannot impersonate owner, initialize workflow in progress or supply unauthorized fields', async () => {
  const data = report();
  await assertFails(setDoc(reportRef('citizen', 'newReport'), { ...data, citizenId: 'otherCitizen' }));
  await assertFails(setDoc(reportRef('citizen', 'newReport'), { ...data, status: 'assigned' }));
  await assertFails(setDoc(reportRef('citizen', 'newReport'), { ...data, mergedCount: 99 }));
});
test('citizen cannot forge initial attribution', async () => {
  const data = report();
  await assertFails(setDoc(reportRef('citizen', 'newReport'), {
    ...data, history: [historyEntry('submitted', 'admin', 'Forged entry')],
  }));
});

// Assignment and state transitions.
test('officer assigns a valid employee in the same department', async () => {
  await assertSucceeds(updateDoc(reportRef('officer', 'submitted'), statusPatch('assigned', 'officer', {
    assignedEmployeeId: 'worker', assignedEmployeeName: actorName('worker'),
  })));
});
test('officer cannot assign nonexistent UID', async () => {
  await assertFails(updateDoc(reportRef('officer', 'submitted'), statusPatch('assigned', 'officer', {
    assignedEmployeeId: 'not-a-real-user', assignedEmployeeName: 'Fake Worker',
  })));
});
for (const uid of ['otherDeptWorker', 'citizen', 'otherOfficer', 'disabled']) {
  test('officer cannot assign ineligible target: ' + uid, async () => {
    await assertFails(updateDoc(reportRef('officer', 'submitted'), statusPatch('assigned', 'officer', {
      assignedEmployeeId: uid, assignedEmployeeName: actorName(uid),
    })));
  });
}
test('officer cannot set assigned status without an assignee', async () => {
  await assertFails(updateDoc(reportRef('officer', 'submitted'), statusPatch('assigned', 'officer', {
    assignedEmployeeId: null, assignedEmployeeName: null,
  })));
});
test('officer cannot forge assignee display name', async () => {
  await assertFails(updateDoc(reportRef('officer', 'submitted'), statusPatch('assigned', 'officer', {
    assignedEmployeeId: 'worker', assignedEmployeeName: 'Impersonated name',
  })));
});
test('employee cannot assign or reassign', async () => {
  await assertFails(updateDoc(reportRef('worker', 'assigned'), statusPatch('assigned', 'worker', {
    assignedEmployeeId: 'otherWorker', assignedEmployeeName: actorName('otherWorker'),
  })));
});
test('employee can start their own assigned report', async () => {
  await assertSucceeds(updateDoc(reportRef('worker', 'assigned'), statusPatch('in_progress', 'worker')));
});
test('employee cannot start unassigned reports', async () => {
  await assertFails(updateDoc(reportRef('worker', 'submitted'), statusPatch('in_progress', 'worker')));
});
test('employee cannot start another employees task', async () => {
  await assertFails(updateDoc(reportRef('worker', 'assignedOther'), statusPatch('in_progress', 'worker')));
});
test('employee cannot skip directly to verified, or alter immutable report fields', async () => {
  await assertFails(updateDoc(reportRef('worker', 'assigned'), statusPatch('verified', 'worker')));
  await assertFails(updateDoc(reportRef('worker', 'assigned'), statusPatch('in_progress', 'worker',
    { citizenId: 'otherCitizen' })));
  await assertFails(updateDoc(reportRef('worker', 'assigned'), statusPatch('in_progress', 'worker',
    { department: SANITATION })));
});
test('citizen cannot close before awaiting-verification', async () => {
  await assertFails(updateDoc(reportRef('citizen', 'assigned'), statusPatch('verified', 'citizen')));
});
test('citizen can verify an owned awaiting-verification report but not another citizens report', async () => {
  await assertFails(updateDoc(reportRef('otherCitizen', 'awaiting'), statusPatch('reopened', 'otherCitizen')));
  await assertSucceeds(updateDoc(reportRef('citizen', 'awaiting'), statusPatch('verified', 'citizen')));
});

// History integrity — existing history array schema. If migrating to immutable
// event docs, adapt these tests to that schema, preserving the same assertions.
test('status transition must append a matching, attributable history entry', async () => {
  await assertFails(updateDoc(reportRef('worker', 'assigned'), {
    status: 'in_progress', updatedAt: serverTimestamp(),
  }));
});
test('status update cannot overwrite existing history even if list length stays constant', async () => {
  const forged = fixtures().assigned.history.map((entry) => ({ ...entry, note: 'Rewritten history' }));
  await assertFails(updateDoc(reportRef('worker', 'assigned'), {
    status: 'in_progress', updatedAt: serverTimestamp(), history: forged,
  }));
});
test('new history entry cannot claim another actor', async () => {
  await assertFails(updateDoc(reportRef('worker', 'assigned'), statusPatch('in_progress', 'worker', {
    history: arrayUnion(historyEntry('in_progress', 'admin')),
  })));
});
test('new history entry cannot claim different status', async () => {
  await assertFails(updateDoc(reportRef('worker', 'assigned'), statusPatch('in_progress', 'worker', {
    history: arrayUnion(historyEntry('verified', 'worker')),
  })));
});
test('citizen verification cannot rewrite existing history', async () => {
  const forged = fixtures().awaiting.history.map((entry) => ({ ...entry, note: 'Fake' }));
  await assertFails(updateDoc(reportRef('citizen', 'awaiting'), {
    status: 'verified', updatedAt: serverTimestamp(), history: forged,
  }));
});
