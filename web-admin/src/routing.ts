import {
  addDoc, collection, doc, onSnapshot, serverTimestamp, updateDoc,
} from 'firebase/firestore';
import { db } from './firebase';
import { toDate } from './reports';

// Live locality routing (Firestore `routingRules/{id}`, Spark plan only).
//
// Data model:
//   routingRules/{id} { locality, category, department,
//     priority: 'High' | 'Normal' | 'Low', active, createdAt }
//
// Rules (../../firebase/firestore.rules): any signed-in user may read
// rules (the mobile app checks them before submitting a report); only
// admins may create/update/delete them. A report submitted through a
// rule carries `routingRuleId` + `routingPriority`, and the security
// rules re-validate department/locality/category against that rule, so
// a citizen cannot invent a department. Reports with no matching rule
// fall back to the fixed category -> department mapping.

export const REPORT_CATEGORIES = [
  'Pothole',
  'Garbage',
  'Streetlight',
  'Sewage leak',
] as const;

export const ROUTING_PRIORITIES = ['High', 'Normal', 'Low'] as const;
export type RoutingPriority = (typeof ROUTING_PRIORITIES)[number];

/** Fallback category -> department mapping (mirrors the mobile app). */
export const CATEGORY_DEPARTMENTS: Record<string, string> = {
  Pothole: 'Roads Department',
  Garbage: 'Sanitation',
  Streetlight: 'Street Lighting',
  'Sewage leak': 'Water & Sewerage',
};

export interface RoutingRule {
  id: string;
  locality: string;
  category: string;
  department: string;
  priority: RoutingPriority | string;
  active: boolean;
  createdAt: Date | null;
}

function asString(value: unknown): string {
  return typeof value === 'string' ? value : '';
}

/**
 * Locality comparison key (T-25 Q1=A area-first): ONLY the part
 * before the first comma, trimmed, single-spaced, lower-cased —
 * so the area-first stored locality "Model Town, 12 Main
 * Boulevard, Lahore" matches a rule for "Model Town". Firestore
 * rules compare split(',')[0].trim().lower() with no whitespace
 * collapse, so both stored keys are canonicalized before writing
 * (canonicalLocality here, the mobile report writer there): the
 * first segment on either document is already single-spaced.
 */
export function normalizeLocality(locality: string): string {
  return locality.split(',')[0].trim().replace(/\s+/g, ' ').toLowerCase();
}

/**
 * Stored routing-rule locality: first comma segment only (the
 * area), trimmed, single-spaced, case preserved, capped at the
 * rules limit of 200 chars.
 */
export function canonicalLocality(locality: string): string {
  return locality.split(',')[0].trim().replace(/\s+/g, ' ').slice(0, 200).trim();
}

export function parseRoutingRule(
  id: string,
  data: Record<string, unknown>,
): RoutingRule {
  return {
    id,
    locality: asString(data.locality),
    category: asString(data.category),
    department: asString(data.department),
    priority: asString(data.priority) || 'Normal',
    active: data.active === true,
    createdAt: toDate(data.createdAt),
  };
}

/** Live routing rules, active first, then locality/category. */
export function subscribeRoutingRules(
  onData: (rules: RoutingRule[]) => void,
  onError: (error: Error) => void,
): () => void {
  return onSnapshot(
    collection(db, 'routingRules'),
    (snapshot) => {
      const rules = snapshot.docs.map((d) => parseRoutingRule(d.id, d.data()));
      rules.sort((a, b) =>
        Number(b.active) - Number(a.active)
        || a.locality.localeCompare(b.locality)
        || a.category.localeCompare(b.category));
      onData(rules);
    },
    (error) => onError(error),
  );
}

export interface NewRoutingRule {
  locality: string;
  category: string;
  department: string;
  priority: RoutingPriority;
}

export async function addRoutingRule(rule: NewRoutingRule): Promise<string> {
  const created = await addDoc(collection(db, 'routingRules'), {
    locality: canonicalLocality(rule.locality),
    category: rule.category,
    department: rule.department,
    priority: rule.priority,
    active: true,
    createdAt: serverTimestamp(),
  });
  return created.id;
}

/** Deactivate (or reactivate) a rule; inactive rules never route. */
export async function setRoutingRuleActive(
  id: string,
  active: boolean,
): Promise<void> {
  await updateDoc(doc(db, 'routingRules', id), { active });
}

export function friendlyRoutingError(error: unknown): string {
  const code = (error as { code?: string })?.code ?? '';
  switch (code) {
    case 'permission-denied':
    case 'firestore/permission-denied':
      return 'Permission denied by Firestore rules. Routing rules need '
        + 'the updated firestore.rules (routingRules: admin write, '
        + 'signed-in read) published in fixly-691c0, and an admin account.';
    case 'unavailable':
    case 'firestore/unavailable':
      return 'Firestore is unreachable right now. Check your connection and try again.';
    default:
      return 'Something went wrong with routing rules. Please try again.';
  }
}
