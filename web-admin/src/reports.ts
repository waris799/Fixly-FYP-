import { useEffect, useState } from 'react';
import {
  Timestamp, arrayUnion, collection, doc, onSnapshot, query,
  serverTimestamp, updateDoc, where,
} from 'firebase/firestore';
import { auth, db } from './firebase';

// Live Fixly reports flow (Firestore `reports/{id}`, Spark plan only).
//
// Data model:
//   reports/{id} { citizenId, citizenName, category, department, locality,
//     latitude, longitude, description, source, status, severity,
//     assignedEmployeeId, assignedEmployeeName, createdAt, updatedAt,
//     history: [{ status, at, by, byUid, note }], photoUrl, photoHash }
//
// Rules (../../firebase/firestore.rules): staff read/update reports in their
// own department, admins read/update all, staff may list users in their
// own department (for the assignment page). List queries must therefore
// be constrained with `where('department', '==', <own department>)`.

export type ReportStatus =
  | 'submitted'
  | 'assigned'
  | 'in_progress'
  | 'awaiting_verification'
  | 'verified'
  | 'reopened';

export const REPORT_STATUSES: ReportStatus[] = [
  'submitted', 'assigned', 'in_progress',
  'awaiting_verification', 'verified', 'reopened',
];

export const STATUS_LABELS: Record<string, string> = {
  submitted: 'Submitted',
  assigned: 'Assigned',
  in_progress: 'In progress',
  awaiting_verification: 'Awaiting verification',
  verified: 'Verified',
  reopened: 'Reopened',
};

export function statusLabel(status: string): string {
  return STATUS_LABELS[status]
    ?? (status ? status.replace(/_/g, ' ') : 'Unknown');
}

/** Statuses that still need a field employee (new or sent back). */
export function needsAssignment(report: LiveReport): boolean {
  return report.status === 'submitted' || report.status === 'reopened';
}

export interface ReportHistoryEntry {
  status: string;
  at: Date | null;
  by: string;
  byUid: string;
  note: string;
}

export interface LiveReport {
  id: string;
  citizenId: string;
  citizenName: string;
  category: string;
  department: string;
  locality: string;
  latitude: number | null;
  longitude: number | null;
  description: string;
  source: string;
  status: ReportStatus | string;
  /**
   * Parsed for forward compatibility only: the rules pin severity
   * null at create and exclude it from updates, so no writer can set
   * it yet and the UI must not display it as if it were live data.
   */
  severity: number | string | null;
  assignedEmployeeId: string | null;
  assignedEmployeeName: string | null;
  createdAt: Date | null;
  updatedAt: Date | null;
  history: ReportHistoryEntry[];
  photoUrl: string | null;
  /**
   * SHA-256 of the report photo recorded at create. Photo storage is
   * not connected yet (rules pin photoUrl null), so the image itself
   * cannot be shown — the hash is displayed honestly instead.
   */
  photoHash: string | null;
  /**
   * Duplicate reports absorbed into this one by deduplication.
   * The mobile app does not write this yet (dedup is a later chunk),
   * so it is 0 until then — never estimated.
   */
  mergedCount: number;
}

/** A field employee from `users/{uid}` (role == 'employee'). */
export interface DepartmentEmployee {
  uid: string;
  name: string;
  email: string;
  department: string;
  /** Rules' validAssignment requires an active employee; absent = active. */
  status: string;
}

// ---------------------------------------------------------------------------
// Parsing helpers (Firestore documents are untyped; be defensive about
// missing/legacy fields instead of crashing the workspace).
// ---------------------------------------------------------------------------

function asString(value: unknown): string {
  return typeof value === 'string' ? value : '';
}

function asNullableString(value: unknown): string | null {
  return typeof value === 'string' && value !== '' ? value : null;
}

/** Coordinate within range, else null (never invent a position). */
function asCoordinate(value: unknown, min: number, max: number): number | null {
  return typeof value === 'number' && Number.isFinite(value) && value >= min && value <= max
    ? value
    : null;
}

/** Firestore Timestamp | Date | epoch ms | ISO string | {seconds} -> Date. */
export function toDate(value: unknown): Date | null {
  if (!value) return null;
  if (value instanceof Timestamp) return value.toDate();
  if (value instanceof Date) return value;
  if (typeof value === 'number') return new Date(value);
  if (typeof value === 'string') {
    const parsed = new Date(value);
    return Number.isNaN(parsed.getTime()) ? null : parsed;
  }
  if (typeof value === 'object') {
    const v = value as { toDate?: unknown; seconds?: unknown; _seconds?: unknown };
    if (typeof v.toDate === 'function') {
      const parsed = (v.toDate as () => unknown).call(value);
      return parsed instanceof Date ? parsed : null;
    }
    const seconds = typeof v.seconds === 'number' ? v.seconds
      : typeof v._seconds === 'number' ? v._seconds : null;
    if (seconds !== null) return new Date(seconds * 1000);
  }
  return null;
}

function parseHistory(value: unknown): ReportHistoryEntry[] {
  if (!Array.isArray(value)) return [];
  return value
    .filter((entry): entry is Record<string, unknown> =>
      typeof entry === 'object' && entry !== null)
    .map((entry) => ({
      status: asString(entry.status),
      at: toDate(entry.at),
      by: asString(entry.by),
      byUid: asString(entry.byUid),
      note: asString(entry.note),
    }));
}

export function parseReport(id: string, data: Record<string, unknown>): LiveReport {
  const severity = typeof data.severity === 'number' || typeof data.severity === 'string'
    ? data.severity
    : null;
  return {
    id,
    citizenId: asString(data.citizenId),
    citizenName: asString(data.citizenName),
    category: asString(data.category),
    department: asString(data.department),
    locality: asString(data.locality),
    latitude: asCoordinate(data.latitude, -90, 90),
    longitude: asCoordinate(data.longitude, -180, 180),
    description: asString(data.description),
    source: asString(data.source),
    status: asString(data.status) || 'submitted',
    severity: severity === '' ? null : severity,
    assignedEmployeeId: asNullableString(data.assignedEmployeeId),
    assignedEmployeeName: asNullableString(data.assignedEmployeeName),
    createdAt: toDate(data.createdAt),
    updatedAt: toDate(data.updatedAt),
    history: parseHistory(data.history),
    photoUrl: asNullableString(data.photoUrl),
    photoHash: asNullableString(data.photoHash),
    mergedCount: typeof data.mergedCount === 'number' && data.mergedCount > 0
      ? Math.floor(data.mergedCount)
      : 0,
  };
}

/** Newest first; a pending server timestamp (null) counts as just created. */
function byCreatedDesc(a: LiveReport, b: LiveReport): number {
  const at = a.createdAt?.getTime() ?? Number.POSITIVE_INFINITY;
  const bt = b.createdAt?.getTime() ?? Number.POSITIVE_INFINITY;
  return bt - at;
}

// ---------------------------------------------------------------------------
// Display formatting
// ---------------------------------------------------------------------------

/** Short, human-scannable report id for tables (full id stays in details). */
export function shortReportId(id: string): string {
  return id.length > 8 ? `#${id.slice(0, 8)}` : `#${id}`;
}

export function formatSeverity(severity: LiveReport['severity']): string {
  if (severity === null || severity === '') return '—';
  if (typeof severity === 'number') {
    return severity >= 0 && severity <= 100 ? `${severity}/100` : `${severity}`;
  }
  return severity;
}

/** 'dashcam' / 'manual_photo' -> 'Dashcam' / 'Manual photo'. */
export function formatSource(source: string): string {
  if (!source) return '—';
  const words = source.replace(/[_-]+/g, ' ').trim();
  return words.charAt(0).toUpperCase() + words.slice(1);
}

function timeOfDay(date: Date): string {
  return date.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
}

/** 'Today, 9:38 AM' / 'Yesterday, 5:14 PM' / '12 Dec 2026, 9:38 AM'. */
export function formatReceived(date: Date | null): string {
  if (!date) return '—';
  const now = new Date();
  const startOfDay = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
  const dayDiff = Math.round((startOfDay(now) - startOfDay(date)) / 86_400_000);
  if (dayDiff === 0) return `Today, ${timeOfDay(date)}`;
  if (dayDiff === 1) return `Yesterday, ${timeOfDay(date)}`;
  const day = date.toLocaleDateString([], { day: 'numeric', month: 'short', year: 'numeric' });
  return `${day}, ${timeOfDay(date)}`;
}

export function formatDateTime(date: Date | null): string {
  return formatReceived(date);
}

// ---------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------

export function friendlyReportError(error: unknown): string {
  const code = (error as { code?: string })?.code ?? '';
  switch (code) {
    case 'permission-denied':
    case 'firestore/permission-denied':
      return 'Permission denied by Firestore rules. Your account can only access '
        + 'reports in its own department — ask the administrator to check your '
        + 'role/department and that the latest rules are published.';
    case 'unavailable':
    case 'firestore/unavailable':
      return 'Firestore is unreachable right now. Check your connection and try again.';
    case 'not-found':
    case 'firestore/not-found':
      return 'That report no longer exists. Go back to the reports list.';
    default:
      return 'Something went wrong loading live reports. Please try again.';
  }
}

export function friendlyEmployeesError(error: unknown): string {
  const code = (error as { code?: string })?.code ?? '';
  if (code === 'permission-denied' || code === 'firestore/permission-denied') {
    return 'Could not load field employees — permission denied by Firestore rules. '
      + 'Listing employees needs the updated rules that let staff list users in '
      + 'their own department; ask the administrator to publish the latest '
      + 'firestore.rules, then reload this page.';
  }
  return 'Could not load field employees. Check your connection and try again.';
}

// ---------------------------------------------------------------------------
// Subscriptions (return the Firestore unsubscribe function)
// ---------------------------------------------------------------------------

/**
 * Live queue for one department. Constrained by department so the query
 * satisfies the security rules; sorted newest-first on the client (no
 * composite index needed on the Spark plan).
 */
export function subscribeDepartmentReports(
  department: string,
  onData: (reports: LiveReport[]) => void,
  onError: (error: Error) => void,
): () => void {
  const reportsQuery = query(
    collection(db, 'reports'),
    where('department', '==', department),
  );
  return onSnapshot(
    reportsQuery,
    (snapshot) => {
      const reports = snapshot.docs.map((d) => parseReport(d.id, d.data()));
      reports.sort(byCreatedDesc);
      onData(reports);
    },
    (error) => onError(error),
  );
}

/** All reports, for the admin workspace (admins may read every report). */
export function subscribeAllReports(
  onData: (reports: LiveReport[]) => void,
  onError: (error: Error) => void,
): () => void {
  return onSnapshot(
    collection(db, 'reports'),
    (snapshot) => {
      const reports = snapshot.docs.map((d) => parseReport(d.id, d.data()));
      reports.sort(byCreatedDesc);
      onData(reports);
    },
    (error) => onError(error),
  );
}

/** One report document, live. onData(null) when it does not exist. */
export function subscribeReport(
  id: string,
  onData: (report: LiveReport | null) => void,
  onError: (error: Error) => void,
): () => void {
  return onSnapshot(
    doc(db, 'reports', id),
    (snapshot) => onData(
      snapshot.exists() ? parseReport(snapshot.id, snapshot.data()) : null,
    ),
    (error) => onError(error),
  );
}

/**
 * Field employees in the officer's department. Both constraints are
 * required: role picks employees, department satisfies the list rule.
 */
export function subscribeDepartmentEmployees(
  department: string,
  onData: (employees: DepartmentEmployee[]) => void,
  onError: (error: Error) => void,
): () => void {
  const employeesQuery = query(
    collection(db, 'users'),
    where('role', '==', 'employee'),
    where('department', '==', department),
  );
  return onSnapshot(
    employeesQuery,
    (snapshot) => {
      const employees = snapshot.docs.map((d) => {
        const data = d.data();
        return {
          uid: d.id,
          name: asString(data.name),
          email: asString(data.email),
          department: asString(data.department),
          status: asString(data.status) || 'active',
        };
      });
      employees.sort((a, b) => (a.name || a.email).localeCompare(b.name || b.email));
      onData(employees);
    },
    (error) => onError(error),
  );
}

// ---------------------------------------------------------------------------
// React hooks wrapping the subscriptions with loading/error state.
// `data === null` means still loading (or failed — check `error`).
// ---------------------------------------------------------------------------

export interface LiveState<T> {
  data: T | null;
  error: string | null;
}

const NO_DEPARTMENT_ERROR =
  'Your account has no department set, so no reports can be loaded. '
  + 'Ask the administrator to set your department in Staff & access.';

export function useDepartmentReports(department: string | undefined): LiveState<LiveReport[]> {
  const [state, setState] = useState<LiveState<LiveReport[]>>({ data: null, error: null });
  useEffect(() => {
    if (!department) {
      setState({ data: null, error: NO_DEPARTMENT_ERROR });
      return undefined;
    }
    setState({ data: null, error: null });
    return subscribeDepartmentReports(
      department,
      (reports) => setState({ data: reports, error: null }),
      (error) => setState({ data: null, error: friendlyReportError(error) }),
    );
  }, [department]);
  return state;
}

export function useAllReports(): LiveState<LiveReport[]> {
  const [state, setState] = useState<LiveState<LiveReport[]>>({ data: null, error: null });
  useEffect(() => subscribeAllReports(
    (reports) => setState({ data: reports, error: null }),
    (error) => setState({ data: null, error: friendlyReportError(error) }),
  ), []);
  return state;
}

/** data: undefined = loading, null = not found / failed (check error). */
export function useReport(id: string | undefined): {
  data: LiveReport | null | undefined;
  error: string | null;
} {
  const [state, setState] = useState<{ data: LiveReport | null | undefined; error: string | null }>(
    { data: undefined, error: null },
  );
  useEffect(() => {
    if (!id) {
      setState({ data: null, error: null });
      return undefined;
    }
    setState({ data: undefined, error: null });
    return subscribeReport(
      id,
      (report) => setState({ data: report, error: null }),
      (error) => setState({ data: null, error: friendlyReportError(error) }),
    );
  }, [id]);
  return state;
}

export function useDepartmentEmployees(
  department: string | undefined,
): LiveState<DepartmentEmployee[]> {
  const [state, setState] = useState<LiveState<DepartmentEmployee[]>>({ data: null, error: null });
  useEffect(() => {
    if (!department) {
      setState({ data: null, error: NO_DEPARTMENT_ERROR });
      return undefined;
    }
    setState({ data: null, error: null });
    return subscribeDepartmentEmployees(
      department,
      (employees) => setState({ data: employees, error: null }),
      (error) => setState({ data: null, error: friendlyEmployeesError(error) }),
    );
  }, [department]);
  return state;
}

// ---------------------------------------------------------------------------
// Writes. Each appends a history entry { status, at, by, byUid, note } and bumps
// updatedAt. `at` uses Timestamp.now() because serverTimestamp() cannot be
// used inside an arrayUnion element; updatedAt uses serverTimestamp().
// ---------------------------------------------------------------------------

function historyEntry(status: ReportStatus, by: string, note: string) {
  // Phase-2 rules pin history to the acting user: byUid must equal
  // request.auth.uid, so it always comes from the authenticated
  // session, never from a caller-supplied name/id.
  const byUid = auth.currentUser?.uid;
  if (!byUid) {
    throw new Error('You are signed out. Sign in again to update this report.');
  }
  return { status, at: Timestamp.now(), by, byUid, note };
}

/** Assign (or reassign) a report to a field employee. */
export async function assignReport(
  reportId: string,
  employee: DepartmentEmployee,
  officerName: string,
): Promise<void> {
  // Rules' validAssignment stores the employee's exact profile name;
  // an email fallback would permission-deny, so refuse honestly here.
  if (!employee.name) {
    throw new Error(
      'This employee profile has no name, and assignment must store the '
      + 'exact profile name. Ask the administrator to set the name in '
      + 'Staff & access first.',
    );
  }
  if (employee.status !== 'active') {
    throw new Error(
      'This employee account is not active, so it cannot be assigned '
      + 'reports. Ask the administrator to re-enable it in Staff & access.',
    );
  }
  const employeeName = employee.name;
  await updateDoc(doc(db, 'reports', reportId), {
    status: 'assigned',
    assignedEmployeeId: employee.uid,
    assignedEmployeeName: employeeName,
    updatedAt: serverTimestamp(),
    history: arrayUnion(historyEntry(
      'assigned', officerName, `Assigned to ${employeeName}`,
    )),
  });
}

/** Verify a completed repair and close the report. */
export async function verifyReport(
  reportId: string,
  officerName: string,
  note: string,
): Promise<void> {
  await updateDoc(doc(db, 'reports', reportId), {
    status: 'verified',
    updatedAt: serverTimestamp(),
    history: arrayUnion(historyEntry(
      'verified', officerName, note.trim() || 'Repair verified by department officer',
    )),
  });
}

/** Reject a repair: reopen the report so it can be assigned again. */
export async function rejectReport(
  reportId: string,
  officerName: string,
  note: string,
): Promise<void> {
  await updateDoc(doc(db, 'reports', reportId), {
    status: 'reopened',
    updatedAt: serverTimestamp(),
    history: arrayUnion(historyEntry(
      'reopened', officerName, note.trim() || 'Repair rejected by department officer',
    )),
  });
}

/**
 * Status an admin escalation may legally move a report to, mirroring
 * the rules' validTransition (no same-status transition exists, so a
 * history-only escalation write would permission-deny):
 * - awaiting_verification -> reopened (sent back to the officer queue)
 * - submitted/assigned/in_progress/reopened with an assignee ->
 *   assigned (returned to the assigned queue; validAssignment still
 *   requires the stored assignee to be an active department employee)
 * Anything else has no legal escalation transition; `reason` says why
 * so the UI can explain instead of firing a doomed write.
 */
export function escalationTarget(
  report: LiveReport,
): { status: ReportStatus } | { status: null; reason: string } {
  if (report.status === 'awaiting_verification') return { status: 'reopened' };
  if (report.status === 'verified') {
    return { status: null, reason: 'This report is verified and closed, so it cannot be escalated.' };
  }
  if (
    report.assignedEmployeeId
    && ['submitted', 'assigned', 'in_progress', 'reopened'].includes(report.status)
  ) {
    return { status: 'assigned' };
  }
  return {
    status: null,
    reason: 'This report has no field employee yet. Assign one first — '
      + 'the security rules allow no escalation transition from an '
      + 'unassigned report.',
  };
}

/**
 * Record an admin escalation: moves the report to its legal escalation
 * status (see escalationTarget) with a history entry, so the
 * department sees the escalation in the report timeline.
 */
export async function escalateReport(
  report: LiveReport,
  adminName: string,
  note: string,
): Promise<void> {
  const target = escalationTarget(report);
  if (target.status === null) throw new Error(target.reason);
  const text = note.trim();
  await updateDoc(doc(db, 'reports', report.id), {
    status: target.status,
    updatedAt: serverTimestamp(),
    history: arrayUnion(historyEntry(
      target.status,
      adminName,
      text
        ? `Escalated to department officer: ${text}`
        : 'Escalated to department officer',
    )),
  });
}
