// Locality metadata consistency emulator cases.
// Run: FIRESTORE_EMULATOR_HOST=localhost:18085 npm test
import { readFileSync } from 'node:fs';
import { initializeTestEnvironment, assertSucceeds, assertFails }
  from '@firebase/rules-unit-testing';
import { Timestamp, doc, setDoc } from 'firebase/firestore';
const [host, port] = (process.env.FIRESTORE_EMULATOR_HOST || 'localhost:18085').split(':');
const rules = readFileSync(new URL('../firestore.rules', import.meta.url), 'utf8');
const testEnv = await initializeTestEnvironment({ projectId: 'fixly-locality-test',
  firestore: { rules, host, port: Number(port) } });
await testEnv.withSecurityRulesDisabled(async (ctx) => {
  await setDoc(doc(ctx.firestore(), 'users/citizen1'),
    { name: 'Citizen One', email: 'c1@fixly.test', role: 'citizen' });
  // T-25 routing rule: area locality, Pothole -> Sanitation.
  await setDoc(doc(ctx.firestore(), 'routingRules/ruleArea'),
    { locality: 'Model Town', category: 'Pothole',
      department: 'Sanitation', priority: 'High', active: true,
      createdAt: Timestamp.now() });
  // Legacy pre-canonicalization rule: internal double space.
  await setDoc(doc(ctx.firestore(), 'routingRules/ruleLegacy'),
    { locality: 'Model  Town', category: 'Pothole',
      department: 'Sanitation', priority: 'High', active: true,
      createdAt: Timestamp.now() });
});
const db = testEnv.authenticatedContext('citizen1', { email: 'c1@fixly.test' }).firestore();
const now = () => Timestamp.now();
const base = (over = {}) => ({
  citizenId: 'citizen1', citizenName: 'Citizen One', category: 'Pothole',
  department: 'Roads Department', routingRuleId: null, routingPriority: null,
  locality: 'Model Town, Lahore', latitude: 31.48, longitude: 74.32,
  gpsAccuracyM: 12, gpsCapturedAt: now(), gpsMocked: false, gpsFlags: [],
  localityVerified: true, localitySource: 'gps-reverse-geocode',
  description: '', source: 'photo', status: 'submitted', severity: null,
  assignedEmployeeId: null, assignedEmployeeName: null,
  createdAt: now(), updatedAt: now(),
  history: [{ status: 'submitted', at: now(), by: 'Citizen One', byUid: 'citizen1', note: null }],
  photoUrl: null, photoHash: null, ...over });
let pass = 0, fail = 0, n = 0;
async function check(name, over, allow) {
  n++;
  try {
    const p = setDoc(doc(db, `reports/loc${n}`), base(over));
    await (allow ? assertSucceeds(p) : assertFails(p));
    pass++; console.log(`PASS ${allow ? 'allow' : 'deny'} ${name}`);
  } catch (e) { fail++; console.log(`FAIL ${name}: ${e.message}`); }
}
await check('verified consistent reverse-geocode', {}, true);
await check('unverified citizen-text no gps', { localityVerified: false,
  localitySource: 'citizen-text', latitude: null, longitude: null,
  gpsAccuracyM: null, gpsCapturedAt: null, gpsFlags: ['no-gps'] }, true);
await check('unverified gallery-manual', { localityVerified: false,
  localitySource: 'gallery-manual', gpsFlags: ['stale-gps'] }, true);
await check('verified citizen-text', { localitySource: 'citizen-text' }, false);
await check('verified gallery-manual', { localitySource: 'gallery-manual' }, false);
await check('verified no coords', { latitude: null, longitude: null }, false);
await check('verified missing accuracy', { gpsAccuracyM: null }, false);
await check('verified poor accuracy', { gpsAccuracyM: 250 }, false);
await check('verified missing time', { gpsCapturedAt: null }, false);
await check('verified mocked', { gpsMocked: true }, false);
await check('verified contradictory flag', { gpsFlags: ['stale-gps'] }, false);
await check('reverse source unverified', { localityVerified: false }, false);
await check('malformed flag value', { localityVerified: false,
  localitySource: 'citizen-text', gpsFlags: ['bogus'] }, false);
await check('malformed verified type', { localityVerified: 'yes' }, false);
await check('unknown extra field', { evil: true }, false);
// T-25 Q1=A area-first routing CREATE checks (incl. fallback).
const routed = { department: 'Sanitation', routingRuleId: 'ruleArea',
  routingPriority: 'High' };
await check('area-first exact address via routing rule',
  { ...routed, locality: 'Model Town, 12 Main Boulevard, Lahore' }, true);
await check('canonical single-spaced area via routing rule',
  { ...routed, locality: 'Model Town, St #10, Lahore' }, true);
await check('street-first via area routing rule',
  { ...routed, locality: '12 Main Boulevard, Model Town, Lahore' }, false);
await check('double-whitespace stored area via routing rule',
  { ...routed, locality: 'Model  Town, Lahore' }, false);
await check('fallback category department no rule', {}, true);
await check('fallback wrong department no rule',
  { department: 'Sanitation' }, false);
await check('locality exactly 200 chars',
  { locality: 'A'.repeat(200) }, true);
await check('locality 201 chars', { locality: 'A'.repeat(201) }, false);
await check('blank spaces locality', { locality: '   ' }, false);
await check('leading comma locality', { locality: ', Sahiwal' }, false);
await check('double leading comma locality', { locality: ',, Sahiwal' }, false);
await check('spaced leading comma locality', { locality: ' , Sahiwal' }, false);
await check('legacy double-space rule routed canonical report',
  { department: 'Sanitation', routingRuleId: 'ruleLegacy',
    routingPriority: 'High', locality: 'Model Town, Lahore' }, false);
console.log(`RESULT: ${pass} passed, ${fail} failed, ${pass + fail} total`);
await testEnv.cleanup();
process.exit(fail ? 1 : 0);
