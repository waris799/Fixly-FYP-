// Shared routing types for the Fixly web interface. All page data is
// live from Firestore (src/reports.ts, src/staff.ts, src/routing.ts);
// pages without a live source yet show an honest empty state instead
// of mock data.

export type Workspace = 'department' | 'admin';

export interface Route {
  workspace: Workspace;
  page: string;
  id?: string;
}

export type Navigate = (route: Route) => void;
