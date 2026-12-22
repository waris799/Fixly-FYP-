// Firestore rules emulator tests — phase 2 candidate rules.
// Covers the 112-case matrix from the 2026-12-21 phase-2 audit
// (28 allow / 84 deny) plus extra cases for the phase-2 restrictions.
//
// Run against a Firestore emulator (see README.md in this folder):
//   FIRESTORE_EMULATOR_HOST=localhost:18085 npm test
import { readFileSync } from 'node:fs';
import {
  initializeTestEnvironment, assertSucceeds, assertFails,
} from '@firebase/rules-unit-testing';
import {
  Timestamp, serverTimestamp, arrayUnion, doc, getDoc, setDoc,
  updateDoc, deleteDoc, collection, getDocs, query, where,
} from 'firebase/firestore';

const [host, port] = (process.env.FIRESTORE_EMULATOR_HOST
  || 'localhost:18085').split(':');
const rules = readFileSync(new URL('../firestore.rules', import.meta.url),
  'utf8');

const testEnv = await initializeTestEnvironment({
  projectId: 'fixly-rules-test',
  firestore: { rules, host, port: Number(port) },
});

const ROADS = 'Roads Department';
const SAN = 'Sanitation';
const now = () => Timestamp.now();
const entry = (status, byUid, by = byUid) =>
  ({ status, at: now(), by, byUid, note: null });

const USERS = {
  admin1: { name: 'Admin One', email: 'admin@fixly.test', role: 'admin' },
  officerRoads: { name: 'Officer Roads', email: 'or@fixly.test', role: 'officer', department: ROADS },
  officerSan: { name: 'Officer San', email: 'os@fixly.test', role: 'officer', department: SAN },
  officerNoDept: { name: 'Officer None', email: 'on@fixly.test', role: 'officer' },
  empRoads: { name: 'Emp Roads', email: 'er@fixly.test', role: 'employee', department: ROADS },
  empRoads2: { name: 'Emp Roads Two', email: 'er2@fixly.test', role: 'employee', department: ROADS },
  empSan: { name: 'Emp San', email: 'es@fixly.test', role: 'employee', department: SAN },
  citizen1: { name: 'Citizen One', email: 'c1@fixly.test', role: 'citizen' },
  citizen2: { name: 'Citizen Two', email: 'c2@fixly.test', role: 'citizen' },
  disabledRoleEmp: { name: 'Disabled Role Emp', email: 'dre@fixly.test', role: 'disabled', department: ROADS },
  statusDisabledEmp: { name: 'Status Disabled Emp', email: 'sde@fixly.test', role: 'employee', department: ROADS, status: 'disabled' },
  disabledCitizen: { name: 'Disabled Citizen', email: 'dc@fixly.test', role: 'disabled' },
  statusDisabledCitizen: { name: 'Status Disabled Citizen', email: 'sdc@fixly.test', role: 'citizen', status: 'disabled' },
  statusDisabledOfficer: { name: 'Status Disabled Officer', email: 'sdo@fixly.test', role: 'officer', department: ROADS, status: 'disabled' },
};

function report(over = {}) {
  const status = over.status || 'submitted';
  const history = [entry('submitted', over.citizenId || 'citizen1', 'Citizen One')];
  if (['assigned', 'in_progress', 'awaiting_verification', 'reopened'].includes(status)) {
    history.push(entry('assigned', 'officerRoads', 'Officer Roads'));
  }
  if (['in_progress', 'awaiting_verification'].includes(status)) {
    history.push(entry('in_progress', over.assignedEmployeeId || 'empRoads'));
  }
  if (status === 'awaiting_verification') {
    history.push(entry('awaiting_verification', over.assignedEmployeeId || 'empRoads'));
  }
  if (status === 'reopened') {
    history.push(entry('in_progress', over.assignedEmployeeId || 'empRoads'));
    history.push(entry('awaiting_verification', over.assignedEmployeeId || 'empRoads'));
    history.push(entry('reopened', over.citizenId || 'citizen1'));
  }
  return {
    citizenId: 'citizen1', citizenName: 'Citizen One',
    category: 'Pothole', department: ROADS,
    locality: 'Model Town, Lahore', latitude: 31.48, longitude: 74.32,
    gpsAccuracyM: 8, description: 'Big pothole', source: 'photo',
    status, severity: null,
    assignedEmployeeId: null, assignedEmployeeName: null,
    createdAt: now(), updatedAt: now(), history,
    photoUrl: null, photoHash: 'a'.repeat(64),
    ...over,
  };
}

const REPORTS = {
  rSubmitted: report(),
  rAssigned: report({ status: 'assigned', assignedEmployeeId: 'empRoads', assignedEmployeeName: 'Emp Roads' }),
  rAssignedColleague: report({ status: 'assigned', assignedEmployeeId: 'empRoads2', assignedEmployeeName: 'Emp Roads Two' }),
  rInProgress: report({ status: 'in_progress', assignedEmployeeId: 'empRoads', assignedEmployeeName: 'Emp Roads' }),
  rAwaiting: report({ status: 'awaiting_verification', assignedEmployeeId: 'empRoads', assignedEmployeeName: 'Emp Roads' }),
  rReopened: report({ status: 'reopened', assignedEmployeeId: 'empRoads', assignedEmployeeName: 'Emp Roads' }),
  rSanitation: report({ category: 'Garbage', department: SAN }),
  rCitizen2: report({ citizenId: 'citizen2', citizenName: 'Citizen Two' }),
  rDisabledCitizen: report({ citizenId: 'disabledCitizen' }),
  rStatusDisabledCitizen: report({ citizenId: 'statusDisabledCitizen' }),
  rDisabledEmpAssigned: report({ status: 'assigned', assignedEmployeeId: 'disabledRoleEmp', assignedEmployeeName: 'Disabled Role Emp' }),
  rStatusDisabledEmp: report({ status: 'assigned', assignedEmployeeId: 'statusDisabledEmp', assignedEmployeeName: 'Status Disabled Emp' }),
};

// 12-entry history: prefix check must stay under the expression limit.
REPORTS.rLongHistory = report({
  status: 'assigned', assignedEmployeeId: 'empRoads',
  assignedEmployeeName: 'Emp Roads',
  history: [
    entry('submitted', 'citizen1'),
    ...Array.from({ length: 10 }, (_, i) =>
      entry(i % 2 ? 'reopened' : 'assigned', 'officerRoads')),
    entry('assigned', 'officerRoads'),
  ],
});

// At-cap histories: 19 -> 20 allowed, 20 -> 21 denied.
const capHistory = (n) => [
  entry('submitted', 'citizen1'),
  ...Array.from({ length: n - 2 }, (_, i) =>
    entry(i % 2 ? 'reopened' : 'assigned', 'officerRoads')),
  entry('assigned', 'officerRoads'),
];
REPORTS.rHistory19 = report({
  status: 'assigned', assignedEmployeeId: 'empRoads',
  assignedEmployeeName: 'Emp Roads', history: capHistory(19),
});
REPORTS.rHistory20 = report({
  status: 'assigned', assignedEmployeeId: 'empRoads',
  assignedEmployeeName: 'Emp Roads', history: capHistory(20),
});

const ROUTING = {
  ruleActive: { locality: 'Model Town', category: 'Pothole', department: SAN, priority: 'High', active: true, createdAt: now() },
  ruleInactive: { locality: 'Model Town', category: 'Pothole', department: SAN, priority: 'High', active: false, createdAt: now() },
};

async function seed() {
  await testEnv.clearFirestore();
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    for (const [id, u] of Object.entries(USERS)) {
      await setDoc(doc(db, 'users', id), { ...u, createdAt: now() });
    }
    for (const [id, r] of Object.entries(REPORTS)) {
      await setDoc(doc(db, 'reports', id), r);
    }
    for (const [id, r] of Object.entries(ROUTING)) {
      await setDoc(doc(db, 'routingRules', id), r);
    }
    await setDoc(doc(db, 'secrets', 'x'), { value: 1 });
  });
}

const ctx = (uid, claims) =>
  testEnv.authenticatedContext(uid, claims).firestore();
const unauth = () => testEnv.unauthenticatedContext().firestore();

// A report update the way the clients send it: status + server
// updatedAt + history with exactly one appended entry.
function transition(db, reportId, to, actorUid, extra = {}, mutateHistory) {
  const old = REPORTS[reportId];
  let history = [...old.history, entry(to, actorUid)];
  if (mutateHistory) history = mutateHistory(history, old);
  return updateDoc(doc(db, 'reports', reportId), {
    status: to, updatedAt: serverTimestamp(), history, ...extra,
  });
}
const assign = (db, reportId, actor, empId, empName, extra = {}, mutate) =>
  transition(db, reportId, 'assigned', actor,
    { assignedEmployeeId: empId, assignedEmployeeName: empName, ...extra },
    mutate);

function newReport(over = {}) {
  const r = report();
  delete r.routingRuleId;
  return { ...r, ...over };
}

const cases = [];
const allow = (name, fn) => cases.push([name, true, fn]);
const deny = (name, fn) => cases.push([name, false, fn]);

// ---- allow (28 from the audit matrix) ----
allow('admin create routing rule', (db) => setDoc(doc(db.admin1, 'routingRules', 'ruleNew'),
  { locality: 'Johar Town', category: 'Garbage', department: SAN, priority: 'Normal', active: true, createdAt: serverTimestamp() }));
allow('admin create staff profile', (db) => setDoc(doc(db.admin1, 'users', 'newEmp'),
  { name: 'New Emp', email: 'ne@fixly.test', role: 'employee', department: ROADS, createdAt: serverTimestamp() }));
allow('admin delete report', (db) => deleteDoc(doc(db.admin1, 'reports', 'rSubmitted')));
allow('admin disable staff (role=disabled keeps dept)', (db) =>
  updateDoc(doc(db.admin1, 'users', 'empRoads'), { role: 'disabled' }));
allow('admin get any report', (db) => getDoc(doc(db.admin1, 'reports', 'rSanitation')));
allow('admin list all reports', (db) => getDocs(collection(db.admin1, 'reports')));
allow('admin list all users', (db) => getDocs(collection(db.admin1, 'users')));
allow('citizen create valid report', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport()));
allow('citizen create via active routing rule', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({
    department: SAN, routingRuleId: 'ruleActive', routingPriority: 'High',
  })));
allow('citizen get own report', (db) => getDoc(doc(db.citizen1, 'reports', 'rSubmitted')));
allow('citizen list own reports query', (db) => getDocs(query(
  collection(db.citizen1, 'reports'), where('citizenId', '==', 'citizen1'))));
allow('citizen read routingRules', (db) => getDoc(doc(db.citizen1, 'routingRules', 'ruleActive')));
allow('citizen reopen own awaiting report', (db) =>
  transition(db.citizen1, 'rAwaiting', 'reopened', 'citizen1'));
allow('citizen self-signup citizen role', () => setDoc(
  doc(ctx('signup1', { email: 'su@fixly.test' }), 'users', 'signup1'),
  { name: 'Sign Up', email: 'su@fixly.test', role: 'citizen', createdAt: serverTimestamp() }));
allow('citizen verify own awaiting report', (db) =>
  transition(db.citizen1, 'rAwaiting', 'verified', 'citizen1'));
allow('disabled user can still get own profile', (db) =>
  getDoc(doc(db.disabledCitizen, 'users', 'disabledCitizen')));
allow('employee get assigned report', (db) => getDoc(doc(db.empRoads, 'reports', 'rAssigned')));
allow('employee list assigned==uid query', (db) => getDocs(query(
  collection(db.empRoads, 'reports'), where('assignedEmployeeId', '==', 'empRoads'))));
allow('employee start assigned work', (db) =>
  transition(db.empRoads, 'rAssigned', 'in_progress', 'empRoads'));
allow('employee submit for verification', (db) =>
  transition(db.empRoads, 'rInProgress', 'awaiting_verification', 'empRoads'));
allow('officer assign valid same-dept employee', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Emp Roads'));
allow('officer client-style arrayUnion assign', (db) =>
  updateDoc(doc(db.officerRoads, 'reports', 'rSubmitted'), {
    status: 'assigned', assignedEmployeeId: 'empRoads',
    assignedEmployeeName: 'Emp Roads', updatedAt: serverTimestamp(),
    history: arrayUnion(entry('assigned', 'officerRoads', 'Officer Roads')),
  }));
allow('officer get own-dept report', (db) => getDoc(doc(db.officerRoads, 'reports', 'rSubmitted')));
allow('officer list own-dept query', (db) => getDocs(query(
  collection(db.officerRoads, 'reports'), where('department', '==', ROADS))));
allow('officer list same-dept users', (db) => getDocs(query(
  collection(db.officerRoads, 'users'),
  where('role', '==', 'employee'), where('department', '==', ROADS))));
allow('officer reassign assigned report', (db) =>
  assign(db.officerRoads, 'rAssigned', 'officerRoads', 'empRoads2', 'Emp Roads Two'));
allow('officer reopen awaiting', (db) =>
  transition(db.officerRoads, 'rAwaiting', 'reopened', 'officerRoads'));
allow('officer verify awaiting', (db) =>
  transition(db.officerRoads, 'rAwaiting', 'verified', 'officerRoads'));

// ---- deny (84 from the audit matrix) ----
deny('admin change profile email (immutable)', (db) =>
  updateDoc(doc(db.admin1, 'users', 'empRoads'), { email: 'other@fixly.test' }));
deny('admin create employee without department', (db) =>
  setDoc(doc(db.admin1, 'users', 'newEmp'),
    { name: 'New Emp', email: 'ne@fixly.test', role: 'employee', createdAt: serverTimestamp() }));
deny('admin create invalid routing rule', (db) =>
  setDoc(doc(db.admin1, 'routingRules', 'ruleBad'),
    { locality: 'Johar Town', category: 'Garbage', department: SAN, priority: 'Urgent', active: true, createdAt: serverTimestamp() }));
deny('admin create leading-empty routing rule', (db) =>
  setDoc(doc(db.admin1, 'routingRules', 'ruleLeadingEmpty'),
    { locality: ', Sahiwal', category: 'Garbage', department: SAN, priority: 'Normal', active: true, createdAt: serverTimestamp() }));
deny('admin self-demote', (db) =>
  updateDoc(doc(db.admin1, 'users', 'admin1'), { role: 'citizen' }));
deny('citizen change category on verify', (db) =>
  transition(db.citizen1, 'rAwaiting', 'verified', 'citizen1', { category: 'Garbage' }));
deny('citizen create GPS out of range', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({ latitude: 999 })));
deny('citizen create bad photoHash', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({ photoHash: 'xyz' })));
deny('citizen create extra field', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({ mergedCount: 3 })));
deny('citizen create history byUid forged', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'),
    newReport({ history: [entry('submitted', 'citizen2')] })));
deny('citizen create invalid category', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'),
    newReport({ category: 'Trash', department: SAN })));
deny('citizen create pre-assigned status', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({ status: 'assigned' })));
deny('citizen create report for other citizen', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({ citizenId: 'citizen2' })));
deny('citizen create routing locality mismatch', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({
    locality: 'Johar Town, Lahore', department: SAN,
    routingRuleId: 'ruleActive', routingPriority: 'High',
  })));
deny('citizen create routing rule', (db) =>
  setDoc(doc(db.citizen1, 'routingRules', 'ruleCitizen'),
    { locality: 'Johar Town', category: 'Garbage', department: SAN, priority: 'Normal', active: true, createdAt: serverTimestamp() }));
deny('citizen create via inactive routing rule', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({
    department: SAN, routingRuleId: 'ruleInactive', routingPriority: 'High',
  })));
deny('citizen create with assignee', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'),
    newReport({ assignedEmployeeId: 'empRoads', assignedEmployeeName: 'Emp Roads' })));
deny('citizen create with severity', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({ severity: 80 })));
deny('citizen create wrong department for category', (db) =>
  setDoc(doc(db.citizen1, 'reports', 'rNew'), newReport({ department: SAN })));
deny('citizen delete own report', (db) => deleteDoc(doc(db.citizen1, 'reports', 'rSubmitted')));
deny('citizen escalate own role to admin', (db) =>
  updateDoc(doc(db.citizen1, 'users', 'citizen1'), { role: 'admin' }));
deny('citizen get other profile', (db) => getDoc(doc(db.citizen1, 'users', 'citizen2')));
deny('citizen get other report', (db) => getDoc(doc(db.citizen1, 'reports', 'rCitizen2')));
deny('citizen list all reports', (db) => getDocs(collection(db.citizen1, 'reports')));
deny('citizen verify other report', (db) =>
  transition(db.citizen2, 'rAwaiting', 'verified', 'citizen2'));
deny('citizen verify submitted report', (db) =>
  transition(db.citizen1, 'rSubmitted', 'verified', 'citizen1'));
deny('employee assign self to unassigned report', (db) =>
  assign(db.empRoads, 'rSubmitted', 'empRoads', 'empRoads', 'Emp Roads'));
deny('employee change category (immutable)', (db) =>
  transition(db.empRoads, 'rAssigned', 'in_progress', 'empRoads', { category: 'Garbage' }));
deny('employee change owner (immutable)', (db) =>
  transition(db.empRoads, 'rAssigned', 'in_progress', 'empRoads', { citizenId: 'empRoads' }));
deny('employee escalate own role to officer', (db) =>
  updateDoc(doc(db.empRoads, 'users', 'empRoads'), { role: 'officer' }));
deny('employee forge history prefix', (db) =>
  transition(db.empRoads, 'rAssigned', 'in_progress', 'empRoads', {},
    (h) => [{ ...h[0], by: 'Forged' }, ...h.slice(1)]));
deny('employee get other-dept report', (db) => getDoc(doc(db.empRoads, 'reports', 'rSanitation')));
deny('employee get report assigned to colleague', (db) =>
  getDoc(doc(db.empRoads, 'reports', 'rAssignedColleague')));
deny('employee get unassigned same-dept report', (db) =>
  getDoc(doc(db.empRoads, 'reports', 'rSubmitted')));
deny('employee history byUid forged', (db) =>
  transition(db.empRoads, 'rAssigned', 'in_progress', 'officerRoads'));
deny('employee list all reports', (db) => getDocs(collection(db.empRoads, 'reports')));
deny('employee list department query', (db) => getDocs(query(
  collection(db.empRoads, 'reports'), where('department', '==', ROADS))));
deny('employee list users', (db) => getDocs(collection(db.empRoads, 'users')));
deny('employee reassign own report to colleague', (db) =>
  assign(db.empRoads, 'rAssigned', 'empRoads', 'empRoads2', 'Emp Roads Two'));
deny('employee skip in_progress', (db) =>
  transition(db.empRoads, 'rAssigned', 'awaiting_verification', 'empRoads'));
deny('employee update unassigned report', (db) =>
  transition(db.empRoads, 'rSubmitted', 'in_progress', 'empRoads'));
deny('employee verify own work', (db) =>
  transition(db.empRoads, 'rAwaiting', 'verified', 'empRoads'));
deny('no-profile get report', () => getDoc(doc(ctx('ghostAuth'), 'reports', 'rSubmitted')));
deny('no-profile read routingRules', () => getDoc(doc(ctx('ghostAuth'), 'routingRules', 'ruleActive')));
deny('officer assign citizen', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'citizen1', 'Citizen One'));
deny('officer assign ghost uid', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'ghostUid', 'Ghost'));
deny('officer assign null employee', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', null, null));
deny('officer assign officer', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'officerRoads', 'Officer Roads'));
deny('officer assign other-dept employee', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empSan', 'Emp San'));
deny('officer assign report in other dept', (db) =>
  assign(db.officerRoads, 'rSanitation', 'officerRoads', 'empSan', 'Emp San'));
deny('officer assign role=disabled employee', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'disabledRoleEmp', 'Disabled Role Emp'));
deny('officer assign status=disabled employee', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'statusDisabledEmp', 'Status Disabled Emp'));
deny('officer assign with spoofed name', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Not Emp Roads'));
deny('officer change department (immutable)', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Emp Roads',
    { department: SAN }));
deny('officer change owner (immutable)', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Emp Roads',
    { citizenId: 'officerRoads' }));
deny('officer create staff profile', (db) =>
  setDoc(doc(db.officerRoads, 'users', 'newEmp'),
    { name: 'New Emp', email: 'ne@fixly.test', role: 'employee', department: ROADS, createdAt: serverTimestamp() }));
deny('officer forge history prefix', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Emp Roads', {},
    (h) => [{ ...h[0], note: 'forged' }, ...h.slice(1)]));
deny('officer get other-dept profile', (db) => getDoc(doc(db.officerRoads, 'users', 'empSan')));
deny('officer get other-dept report', (db) => getDoc(doc(db.officerRoads, 'reports', 'rSanitation')));
deny('officer history byUid forged', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'admin1', 'empRoads', 'Emp Roads'));
deny('officer history entry status mismatch', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Emp Roads', {},
    (h) => [...h.slice(0, -1), entry('submitted', 'officerRoads')]));
deny('officer history grows by two', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Emp Roads', {},
    (h) => [...h, entry('assigned', 'officerRoads')]));
deny('officer history shrink', (db) =>
  assign(db.officerRoads, 'rAssigned', 'officerRoads', 'empRoads2', 'Emp Roads Two', {},
    (h) => h.slice(0, -1)));
deny('officer illegal submitted->awaiting', (db) =>
  transition(db.officerRoads, 'rSubmitted', 'awaiting_verification', 'officerRoads'));
deny('officer illegal submitted->verified', (db) =>
  transition(db.officerRoads, 'rSubmitted', 'verified', 'officerRoads'));
deny('officer list all reports', (db) => getDocs(collection(db.officerRoads, 'reports')));
deny('officer list all users', (db) => getDocs(collection(db.officerRoads, 'users')));
deny('officer list other-dept query', (db) => getDocs(query(
  collection(db.officerRoads, 'reports'), where('department', '==', SAN))));
deny('officer same-status history append', (db) =>
  transition(db.officerRoads, 'rSubmitted', 'submitted', 'officerRoads'));
deny('officer set severity', (db) =>
  assign(db.officerRoads, 'rSubmitted', 'officerRoads', 'empRoads', 'Emp Roads',
    { severity: 5 }));
deny('officer without department get report', (db) =>
  getDoc(doc(db.officerNoDept, 'reports', 'rSubmitted')));
deny('role=disabled citizen get own report', (db) =>
  getDoc(doc(db.disabledCitizen, 'reports', 'rDisabledCitizen')));
deny('role=disabled employee get assigned-style report', (db) =>
  getDoc(doc(db.disabledRoleEmp, 'reports', 'rDisabledEmpAssigned')));
deny('signup as officer', () => setDoc(
  doc(ctx('signup2', { email: 'su2@fixly.test' }), 'users', 'signup2'),
  { name: 'Sign Up', email: 'su2@fixly.test', role: 'officer', createdAt: serverTimestamp() }));
deny('signup email mismatch', () => setDoc(
  doc(ctx('signup3', { email: 'real@fixly.test' }), 'users', 'signup3'),
  { name: 'Sign Up', email: 'fake@fixly.test', role: 'citizen', createdAt: serverTimestamp() }));
deny('signup for another uid', () => setDoc(
  doc(ctx('signup4', { email: 'su4@fixly.test' }), 'users', 'someoneElse'),
  { name: 'Sign Up', email: 'su4@fixly.test', role: 'citizen', createdAt: serverTimestamp() }));
deny('signup with department key', () => setDoc(
  doc(ctx('signup5', { email: 'su5@fixly.test' }), 'users', 'signup5'),
  { name: 'Sign Up', email: 'su5@fixly.test', role: 'citizen', department: ROADS, createdAt: serverTimestamp() }));
deny('status=disabled employee update assigned report', (db) =>
  transition(db.statusDisabledEmp, 'rStatusDisabledEmp', 'in_progress', 'statusDisabledEmp'));
deny('status=disabled officer get dept report', (db) =>
  getDoc(doc(db.statusDisabledOfficer, 'reports', 'rSubmitted')));
deny('unauth create report', () =>
  setDoc(doc(unauth(), 'reports', 'rNew'), newReport()));
deny('unauth get report', () => getDoc(doc(unauth(), 'reports', 'rSubmitted')));
deny('unauth get user', () => getDoc(doc(unauth(), 'users', 'citizen1')));
deny('unauth list reports', () => getDocs(collection(unauth(), 'reports')));
deny('unauth read routingRules', () => getDoc(doc(unauth(), 'routingRules', 'ruleActive')));
deny('unknown collection read', (db) => getDoc(doc(db.admin1, 'secrets', 'x')));

// ---- extra phase-2 cases ----
allow('officer get same-dept profile', (db) => getDoc(doc(db.officerRoads, 'users', 'empRoads')));
allow('admin list routingRules incl inactive', (db) =>
  getDocs(collection(db.admin1, 'routingRules')));
allow('citizen list active routingRules query', (db) => getDocs(query(
  collection(db.citizen1, 'routingRules'), where('active', '==', true))));
allow('admin assign valid employee (validated)', (db) =>
  assign(db.admin1, 'rSubmitted', 'admin1', 'empRoads', 'Emp Roads'));
allow('employee restart reopened assigned work', (db) =>
  transition(db.empRoads, 'rReopened', 'in_progress', 'empRoads'));
allow('admin disable staff via status=disabled', (db) =>
  updateDoc(doc(db.admin1, 'users', 'empRoads'), { status: 'disabled' }));
deny('citizen get inactive routing rule', (db) =>
  getDoc(doc(db.citizen1, 'routingRules', 'ruleInactive')));
deny('citizen list all routingRules', (db) =>
  getDocs(collection(db.citizen1, 'routingRules')));
deny('admin illegal submitted->verified (validated)', (db) =>
  transition(db.admin1, 'rSubmitted', 'verified', 'admin1'));
deny('admin assign spoofed name (validated)', (db) =>
  assign(db.admin1, 'rSubmitted', 'admin1', 'empRoads', 'Spoofed'));
deny('officer start work (employee transition)', (db) =>
  transition(db.officerRoads, 'rAssigned', 'in_progress', 'officerRoads'));
deny('officer submit for verification (employee transition)', (db) =>
  transition(db.officerRoads, 'rInProgress', 'awaiting_verification', 'officerRoads'));
deny('status=disabled citizen get own report', (db) =>
  getDoc(doc(db.statusDisabledCitizen, 'reports', 'rStatusDisabledCitizen')));
deny('admin delete self', (db) => deleteDoc(doc(db.admin1, 'users', 'admin1')));
deny('citizen verify with legacy history entry (no byUid)', (db) =>
  transition(db.citizen1, 'rAwaiting', 'verified', 'citizen1', {},
    (h) => [...h.slice(0, -1),
      { status: 'verified', at: now(), by: 'Citizen One', note: null }]));
deny('employee update without history append', (db) =>
  updateDoc(doc(db.empRoads, 'reports', 'rAssigned'),
    { status: 'in_progress', updatedAt: serverTimestamp() }));

allow('employee update report with 12-entry history', (db) =>
  transition(db.empRoads, 'rLongHistory', 'in_progress', 'empRoads'));
deny('employee forge deep history prefix (entry 10)', (db) =>
  transition(db.empRoads, 'rLongHistory', 'in_progress', 'empRoads', {},
    (h) => h.map((e, i) => (i === 10 ? { ...e, by: 'Forged' } : e))));
allow('citizen get absent report (outbox reconcile)', (db) =>
  getDoc(doc(db.citizen1, 'reports', 'rAbsent')));
deny('unauth get absent report', () =>
  getDoc(doc(unauth(), 'reports', 'rAbsent')));
allow('employee append history 19 to cap 20', (db) =>
  transition(db.empRoads, 'rHistory19', 'in_progress', 'empRoads'));
deny('employee append history at cap 20 to 21', (db) =>
  transition(db.empRoads, 'rHistory20', 'in_progress', 'empRoads'));

let passed = 0;
const failures = [];
for (const [name, shouldAllow, fn] of cases) {
  await seed();
  const dbs = {};
  for (const uid of Object.keys(USERS)) dbs[uid] = ctx(uid);
  try {
    await (shouldAllow ? assertSucceeds(fn(dbs)) : assertFails(fn(dbs)));
    passed++;
    console.log(`PASS ${shouldAllow ? 'allow' : 'deny '} ${name}`);
  } catch (e) {
    failures.push(name);
    console.log(`FAIL ${shouldAllow ? 'allow' : 'deny '} ${name}: ${e.message}`);
  }
}
console.log(`\nRESULT: ${passed} passed, ${failures.length} failed, ${cases.length} total`);
if (failures.length) console.log(`FAILURES: ${failures.join(' | ')}`);
await testEnv.cleanup();
process.exit(failures.length ? 1 : 0);
