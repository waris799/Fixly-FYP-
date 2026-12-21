import { useEffect, useState } from 'react';
import { onAuthStateChanged, signOut } from 'firebase/auth';
import type { Route } from './data';
import { auth, fetchUserProfile, workspaceForRole } from './firebase';
import type { UserProfile } from './firebase';
import { Brand } from './components/Icon';
import Sidebar from './components/Sidebar';
import SignIn from './pages/SignIn';
import {
  Assignment, DepartmentOverview, DepartmentReports, Employees,
  MaintenanceMap, ReportDetails, VerificationQueue, VerifyRepair,
} from './pages/Department';
import {
  AdminOverview, AiReviewDetail, AiReviewQueue, Analytics, AuditLog,
  Complaints, Departments, EditAccess, EscalationDetail, LocalityRouting,
  MergeDetails, MergeHistory, StaffAccess,
} from './pages/Admin';

const pageTitles: Record<string, string> = {
  overview: 'Overview', reports: 'Reports', 'report-details': 'Report details',
  assignment: 'Assignment', map: 'Maintenance map', employees: 'Field employees',
  verification: 'Repair verification', 'verify-repair': 'Verify repair',
  departments: 'Departments', staff: 'Staff & access', 'edit-access': 'Edit access',
  routing: 'Locality routing', 'ai-review': 'AI review',
  'review-first': 'First AI review', 'review-second': 'Second AI review',
  merges: 'Merge history', 'merge-details': 'Merge details',
  complaints: 'Complaints', escalation: 'Escalation', analytics: 'Analytics',
  audit: 'Audit log',
};

type AuthState =
  | { status: 'loading' }
  | { status: 'signedOut' }
  | { status: 'signedIn'; profile: UserProfile };

export default function App() {
  const [authState, setAuthState] = useState<AuthState>({ status: 'loading' });
  const [notice, setNotice] = useState<string | null>(null);
  const [route, setRoute] = useState<Route>({ workspace: 'department', page: 'overview' });

  // Firebase Auth persists the session, so a returning user with a valid
  // dashboard role goes straight to their workspace. The role comes from
  // the Firestore users/{uid} document: admin -> administration,
  // officer -> department. Field employees, citizens, disabled accounts
  // (status other than 'active', mirroring the rules' activeRole) and
  // accounts without a profile document have no dashboard access and
  // are signed back out with an honest notice.
  useEffect(() => {
    let cancelled = false;
    const unsubscribe = onAuthStateChanged(auth, async (user) => {
      if (!user) {
        if (!cancelled) setAuthState({ status: 'signedOut' });
        return;
      }
      try {
        const profile = await fetchUserProfile(user.uid);
        const workspace = workspaceForRole(profile?.role, profile?.status);
        if (!profile || !workspace) {
          await signOut(auth);
          if (!cancelled) {
            setNotice(profile?.status !== undefined && profile.status !== 'active'
              ? 'This account has been disabled. Ask the administrator to re-enable it.'
              : profile?.role === 'employee'
                ? 'Field employee accounts use the Fixly mobile app, not this dashboard.'
                : 'This account does not have dashboard access');
            setAuthState({ status: 'signedOut' });
          }
          return;
        }
        if (!cancelled) {
          setNotice(null);
          setRoute({ workspace, page: 'overview' });
          setAuthState({ status: 'signedIn', profile });
        }
      } catch {
        await signOut(auth).catch(() => undefined);
        if (!cancelled) {
          setNotice('Could not verify your account access. Please try again.');
          setAuthState({ status: 'signedOut' });
        }
      }
    });
    return () => {
      cancelled = true;
      unsubscribe();
    };
  }, []);

  if (authState.status === 'loading') {
    return (
      <main className="sign-in">
        <section className="sign-in-card">
          <Brand />
          <p className="sign-in-note">Checking your session…</p>
        </section>
      </main>
    );
  }

  if (authState.status === 'signedOut') {
    return <SignIn notice={notice} clearNotice={() => setNotice(null)} />;
  }

  const isDept = route.workspace === 'department';

  return (
    <div className="app-shell">
      <Sidebar route={route} navigate={setRoute} profile={authState.profile}
        onSignOut={() => setAuthState({ status: 'signedOut' })} />
      <div className="main-column">
        <header className="topbar">
          <span className="breadcrumb">
            {isDept ? 'Department workspace' : 'Administration'}
            <span className="breadcrumb-sep">›</span>
            <strong>{pageTitles[route.page] ?? route.page}</strong>
          </span>
          <span className="topbar-date">
            {new Date().toLocaleDateString(undefined, {
              day: 'numeric', month: 'short', year: 'numeric',
            })}
          </span>
        </header>
        <main className="content">
          {isDept ? (
            <>
              {route.page === 'overview' && <DepartmentOverview navigate={setRoute} profile={authState.profile} />}
              {route.page === 'reports' && <DepartmentReports navigate={setRoute} profile={authState.profile} />}
              {route.page === 'report-details' && <ReportDetails navigate={setRoute} profile={authState.profile} id={route.id} />}
              {route.page === 'assignment' && <Assignment navigate={setRoute} profile={authState.profile} id={route.id} />}
              {route.page === 'map' && <MaintenanceMap navigate={setRoute} profile={authState.profile} />}
              {route.page === 'employees' && <Employees navigate={setRoute} profile={authState.profile} />}
              {route.page === 'verification' && <VerificationQueue navigate={setRoute} profile={authState.profile} />}
              {route.page === 'verify-repair' && <VerifyRepair navigate={setRoute} profile={authState.profile} id={route.id} />}
            </>
          ) : (
            <>
              {route.page === 'overview' && <AdminOverview navigate={setRoute} />}
              {route.page === 'departments' && <Departments />}
              {route.page === 'staff' && <StaffAccess navigate={setRoute} />}
              {route.page === 'edit-access' && <EditAccess navigate={setRoute} id={route.id} />}
              {route.page === 'routing' && <LocalityRouting />}
              {route.page === 'ai-review' && <AiReviewQueue navigate={setRoute} />}
              {route.page === 'review-first' && <AiReviewDetail navigate={setRoute} id={route.id} stage="first" />}
              {route.page === 'review-second' && <AiReviewDetail navigate={setRoute} id={route.id} stage="second" />}
              {route.page === 'merges' && <MergeHistory navigate={setRoute} />}
              {route.page === 'merge-details' && <MergeDetails navigate={setRoute} id={route.id} />}
              {route.page === 'complaints' && <Complaints navigate={setRoute} />}
              {route.page === 'escalation' && <EscalationDetail navigate={setRoute} id={route.id} />}
              {route.page === 'analytics' && <Analytics />}
              {route.page === 'audit' && <AuditLog />}
            </>
          )}
        </main>
      </div>
    </div>
  );
}
