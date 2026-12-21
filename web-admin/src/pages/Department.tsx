import { useMemo, useState } from 'react';
import type { Navigate } from '../data';
import type { UserProfile } from '../firebase';
import {
  REPORT_STATUSES, assignReport, formatReceived, formatSeverity, formatSource,
  friendlyReportError, needsAssignment, rejectReport, shortReportId,
  statusLabel, useDepartmentEmployees, useDepartmentReports, useReport,
  verifyReport,
} from '../reports';
import type { DepartmentEmployee, LiveReport } from '../reports';
import Chart from '../components/Chart';
import DataTable from '../components/DataTable';
import Icon from '../components/Icon';
import MapPanel from '../components/MapPanel';
import MetricCard from '../components/MetricCard';
import StatusPill from '../components/StatusPill';
import { EvidencePhoto, Facts, GhostButton, PageHeader, Panel, PrimaryButton } from '../components/ui';

// Department workspace — live Firestore reports for the signed-in staff
// member's department (see src/reports.ts). Design matches the original
// wireframe pages; only the data is real now.

const go = (navigate: Navigate, page: string, id?: string) =>
  navigate({ workspace: 'department', page, id });

interface PageProps {
  navigate: Navigate;
  profile: UserProfile;
}

function officerName(profile: UserProfile): string {
  return profile.name || profile.email || 'Department officer';
}

function reportColumns() {
  return [
    {
      header: 'Report',
      render: (r: LiveReport) => (
        <strong>{shortReportId(r.id)} · {r.category || 'Report'}</strong>
      ),
    },
    { header: 'Locality', render: (r: LiveReport) => r.locality || '—' },
    { header: 'Source', render: (r: LiveReport) => formatSource(r.source) },
    { header: 'Received', render: (r: LiveReport) => formatReceived(r.createdAt) },
    { header: 'Severity', render: (r: LiveReport) => formatSeverity(r.severity) },
    { header: 'Status', render: (r: LiveReport) => <StatusPill status={statusLabel(r.status)} /> },
  ];
}

/** Search + status filter toolbar (same look as the static wireframe one). */
function SearchToolbar({ placeholder, search, onSearch, filter, onFilter, filterOptions, filterLabel }: {
  placeholder: string;
  search: string;
  onSearch: (value: string) => void;
  filter: string;
  onFilter: (value: string) => void;
  filterOptions: { value: string; label: string }[];
  filterLabel: string;
}) {
  return (
    <div className="toolbar">
      <label className="search">
        <Icon name="search" size={17} />
        <input type="search" placeholder={placeholder} aria-label={placeholder}
          value={search} onChange={(e) => onSearch(e.target.value)} />
      </label>
      <select className="filter-btn" aria-label={filterLabel}
        value={filter} onChange={(e) => onFilter(e.target.value)}>
        {filterOptions.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
      </select>
    </div>
  );
}

function matchesSearch(report: LiveReport, search: string): boolean {
  const q = search.trim().toLowerCase();
  if (!q) return true;
  return [report.id, shortReportId(report.id), report.category, report.locality,
    report.citizenName, report.assignedEmployeeName ?? '', statusLabel(report.status)]
    .join(' ').toLowerCase().includes(q);
}

/** Loading / error / empty block shared by the live panels. */
function LiveState({ error, loading, emptyText }: {
  error: string | null;
  loading: boolean;
  emptyText?: string;
}) {
  if (error) return <p className="notice-error" role="alert">{error}</p>;
  if (loading) return <p className="muted">Loading live reports…</p>;
  if (emptyText) return <p className="empty-state">{emptyText}</p>;
  return null;
}

/** Report photo when one exists; labelled placeholder until photos land. */
function Evidence({ report, repaired = false }: { report: LiveReport; repaired?: boolean }) {
  if (report.photoUrl && !repaired) {
    return (
      <figure className="evidence">
        <img src={report.photoUrl} alt={`${report.category || 'Report'} evidence`} />
        <figcaption>{formatSource(report.source)} evidence · {formatReceived(report.createdAt)}</figcaption>
      </figure>
    );
  }
  return (
    <EvidencePhoto
      repaired={repaired}
      label={repaired
        ? 'No repair photo attached yet'
        : `No photo attached yet · ${formatSource(report.source)} report`}
    />
  );
}

function HistoryTable({ report }: { report: LiveReport }) {
  if (report.history.length === 0) {
    return <p className="empty-state">No history recorded for this report yet.</p>;
  }
  return (
    <DataTable
      columns={[
        { header: 'Status', render: (h) => <StatusPill status={statusLabel(h.status)} /> },
        { header: 'When', render: (h) => formatReceived(h.at) },
        { header: 'By', render: (h) => h.by || '—' },
        { header: 'Note', render: (h) => h.note || '—' },
      ]}
      rows={report.history} />
  );
}

/** Open (not verified) reports grouped by locality, largest group first. */
function hotspots(reports: LiveReport[]) {
  const groups = new Map<string, { locality: string; count: number; highest: number | null }>();
  for (const report of reports) {
    if (report.status === 'verified') continue;
    const locality = report.locality || 'Unknown locality';
    const group = groups.get(locality) ?? { locality, count: 0, highest: null };
    group.count += 1;
    if (typeof report.severity === 'number') {
      group.highest = group.highest === null
        ? report.severity : Math.max(group.highest, report.severity);
    }
    groups.set(locality, group);
  }
  return [...groups.values()].sort((a, b) => b.count - a.count);
}

/** Reports received per day over the last 7 days (today last). */
function lastSevenDays(reports: LiveReport[]) {
  const labels: string[] = [];
  const primary: number[] = [];
  const today = new Date();
  for (let offset = 6; offset >= 0; offset -= 1) {
    const day = new Date(today.getFullYear(), today.getMonth(), today.getDate() - offset);
    labels.push(day.toLocaleDateString([], { day: 'numeric', month: 'short' }));
    primary.push(reports.filter((r) => r.createdAt
      && r.createdAt.getFullYear() === day.getFullYear()
      && r.createdAt.getMonth() === day.getMonth()
      && r.createdAt.getDate() === day.getDate()).length);
  }
  return { labels, primary };
}

function countByStatus(reports: LiveReport[], status: string): number {
  return reports.filter((r) => r.status === status).length;
}

/** Active / completed load for one employee, from the department's reports. */
function employeeLoad(reports: LiveReport[] | null, uid: string) {
  if (!reports) return { active: '—', completed: '—' };
  const mine = reports.filter((r) => r.assignedEmployeeId === uid);
  return {
    active: mine.filter((r) => r.status !== 'verified').length,
    completed: mine.filter((r) => r.status === 'verified').length,
  };
}

export function DepartmentOverview({ navigate, profile }: PageProps) {
  const { data: reports, error } = useDepartmentReports(profile.department);
  const department = profile.department || 'Department workspace';
  const list = reports ?? [];
  const submitted = countByStatus(list, 'submitted');
  const reopened = countByStatus(list, 'reopened');
  const inProgressLocalities = new Set(
    list.filter((r) => r.status === 'in_progress').map((r) => r.locality).filter(Boolean),
  ).size;
  const metrics = [
    {
      label: 'Needs assignment', icon: 'report', strong: true,
      value: reports ? submitted + reopened : '—',
      note: reports ? `${submitted} submitted · ${reopened} reopened` : 'Loading…',
    },
    {
      label: 'Assigned', icon: 'people',
      value: reports ? countByStatus(list, 'assigned') : '—',
      note: 'With a field employee',
    },
    {
      label: 'In progress', icon: 'road',
      value: reports ? countByStatus(list, 'in_progress') : '—',
      note: reports
        ? `Across ${inProgressLocalities} ${inProgressLocalities === 1 ? 'locality' : 'localities'}`
        : 'Loading…',
    },
    {
      label: 'To verify', icon: 'shield',
      value: reports ? countByStatus(list, 'awaiting_verification') : '—',
      note: 'Awaiting officer verification',
    },
  ];
  const groups = hotspots(list);
  return (
    <>
      <PageHeader title={department}
        subtitle={`Review reports routed to ${department} and coordinate the field repair queue.`}
        action={<PrimaryButton onClick={() => go(navigate, 'reports')}>→ Open reports</PrimaryButton>} />
      {error && <p className="notice-error" role="alert">{error}</p>}
      <div className="metric-grid">
        {metrics.map((m) => <MetricCard key={m.label} {...m} />)}
      </div>
      <div className="split-2-1">
        <Panel title="Incoming reports" subtitle="Reports received over the last 7 days">
          {reports
            ? <Chart {...lastSevenDays(list)} />
            : <p className="muted">{error ? 'Live reports unavailable.' : 'Loading live reports…'}</p>}
        </Panel>
        <Panel title="Maintenance hotspots" subtitle="Nearby issues grouped for field planning">
          <MapPanel reports={list} />
          <p className="highlight-note">
            {reports && groups.length > 0
              ? `Largest active group · ${groups[0].locality} (${groups[0].count} open)`
              : reports ? 'No open reports right now' : 'Loading live reports…'}
          </p>
        </Panel>
      </div>
      <Panel title="Recent reports">
        <LiveState error={null} loading={!reports && !error}
          emptyText={error
            ? 'Live reports unavailable — see the error above.'
            : reports && list.length === 0
              ? `No reports for ${department} yet. New citizen reports routed here will appear live.`
              : undefined} />
        {reports && list.length > 0 && (
          <DataTable columns={reportColumns()} rows={list.slice(0, 3)}
            onRowClick={(r) => go(navigate, 'report-details', r.id)} />
        )}
      </Panel>
    </>
  );
}

export function DepartmentReports({ navigate, profile }: PageProps) {
  const { data: reports, error } = useDepartmentReports(profile.department);
  const [search, setSearch] = useState('');
  const [statusFilter, setStatusFilter] = useState('all');
  const department = profile.department || 'your department';
  const visible = useMemo(() => (reports ?? []).filter((r) =>
    (statusFilter === 'all' || r.status === statusFilter) && matchesSearch(r, search)),
  [reports, search, statusFilter]);
  return (
    <>
      <PageHeader title="Reports"
        subtitle={`Track reports assigned to ${department} and choose a field employee for each repair.`} />
      <Panel title="Department reports">
        <SearchToolbar placeholder="Search reports or localities"
          search={search} onSearch={setSearch}
          filter={statusFilter} onFilter={setStatusFilter}
          filterLabel="Filter by status"
          filterOptions={[
            { value: 'all', label: 'All statuses' },
            ...REPORT_STATUSES.map((s) => ({ value: s, label: statusLabel(s) })),
          ]} />
        <LiveState error={error} loading={!reports && !error}
          emptyText={reports && reports.length === 0
            ? `No reports for ${department} yet. New citizen reports routed here will appear live.`
            : reports && visible.length === 0
              ? 'No reports match this search/filter.'
              : undefined} />
        {visible.length > 0 && (
          <DataTable columns={reportColumns()} rows={visible}
            onRowClick={(r) => go(navigate, 'report-details', r.id)}
            footer={`Showing ${visible.length} of ${reports?.length ?? 0} reports`} />
        )}
      </Panel>
    </>
  );
}

export function ReportDetails({ navigate, profile, id }: PageProps & { id?: string }) {
  const { data: report, error } = useReport(id);
  if (!report) {
    return (
      <>
        <PageHeader title="Report details"
          subtitle={error ? 'This report could not be loaded.'
            : id ? 'Loading report…' : 'Choose a report from the reports list.'} />
        <Panel title="Report">
          <LiveState error={error} loading={Boolean(id) && !error && report === undefined}
            emptyText={!error && (report === null)
              ? 'This report does not exist, or it belongs to another department.'
              : undefined} />
          <div className="button-row">
            <GhostButton onClick={() => go(navigate, 'reports')}>Back to reports</GhostButton>
          </div>
        </Panel>
      </>
    );
  }
  const action = report.status === 'awaiting_verification'
    ? <PrimaryButton onClick={() => go(navigate, 'verify-repair', report.id)}>Verify repair</PrimaryButton>
    : report.status === 'verified'
      ? undefined
      : (
        <PrimaryButton onClick={() => go(navigate, 'assignment', report.id)}>
          {needsAssignment(report) ? 'Assign field repair' : 'Reassign field repair'}
        </PrimaryButton>
      );
  return (
    <>
      <PageHeader title={`${shortReportId(report.id)} · ${report.category || 'Report'}`}
        subtitle={`${report.locality || 'Unknown locality'} · routed to ${report.department || profile.department || 'department'}.`}
        action={action} />
      <div className="split-1-1">
        <Panel title="Evidence">
          <Evidence report={report} />
        </Panel>
        <Panel title="Report facts">
          <Facts rows={[
            ['Status', <StatusPill status={statusLabel(report.status)} />],
            ['Severity', formatSeverity(report.severity)],
            ['Department', report.department || '—'],
            ['Locality', report.locality || '—'],
            ['Source', formatSource(report.source)],
            ['Received', formatReceived(report.createdAt)],
            ['Last updated', formatReceived(report.updatedAt)],
            ['Reported by', report.citizenName || '—'],
            ['Assigned to', report.assignedEmployeeName || 'Not yet assigned'],
            ['Report ID', report.id],
          ]} />
          <div className="button-row">
            <GhostButton onClick={() => go(navigate, 'reports')}>Back to reports</GhostButton>
            <GhostButton onClick={() => go(navigate, 'map')}>View on map</GhostButton>
          </div>
        </Panel>
      </div>
      <Panel title="Description">
        <p>{report.description || 'No description provided.'}</p>
      </Panel>
      <Panel title="History">
        <HistoryTable report={report} />
      </Panel>
    </>
  );
}

export function Assignment({ navigate, profile, id }: PageProps & { id?: string }) {
  const { data: report, error: reportError } = useReport(id);
  const { data: reports, error: reportsError } = useDepartmentReports(profile.department);
  const { data: employees, error: employeesError } = useDepartmentEmployees(profile.department);
  const [search, setSearch] = useState('');
  const [assigningUid, setAssigningUid] = useState<string | null>(null);
  const [assignError, setAssignError] = useState<string | null>(null);
  const department = profile.department || 'your department';

  // No report chosen yet: pick one that still needs a field employee.
  if (!id) {
    const queue = (reports ?? []).filter(needsAssignment);
    return (
      <>
        <PageHeader title="Assign field repair"
          subtitle="Choose a report that still needs a field employee." />
        <Panel title="Reports needing assignment">
          <LiveState error={reportsError} loading={!reports && !reportsError}
            emptyText={reports && queue.length === 0
              ? 'Nothing waiting for assignment right now.'
              : undefined} />
          {queue.length > 0 && (
            <DataTable columns={reportColumns()} rows={queue}
              onRowClick={(r) => go(navigate, 'assignment', r.id)}
              footer={`${queue.length} reports needing assignment`} />
          )}
          <div className="button-row">
            <GhostButton onClick={() => go(navigate, 'reports')}>Back to reports</GhostButton>
          </div>
        </Panel>
      </>
    );
  }

  if (!report) {
    return (
      <>
        <PageHeader title="Assign field repair"
          subtitle={reportError ? 'This report could not be loaded.' : 'Loading report…'} />
        <Panel title="Available field employees">
          <LiveState error={reportError} loading={!reportError && report === undefined}
            emptyText={!reportError && report === null
              ? 'This report does not exist, or it belongs to another department.'
              : undefined} />
          <div className="button-row">
            <GhostButton onClick={() => go(navigate, 'reports')}>Back to reports</GhostButton>
          </div>
        </Panel>
      </>
    );
  }

  const assignable = needsAssignment(report)
    || report.status === 'assigned' || report.status === 'in_progress';
  const visibleEmployees = (employees ?? []).filter((e) =>
    `${e.name} ${e.email}`.toLowerCase().includes(search.trim().toLowerCase()));

  const assign = async (employee: DepartmentEmployee) => {
    setAssignError(null);
    setAssigningUid(employee.uid);
    try {
      await assignReport(report.id, employee, officerName(profile));
      go(navigate, 'report-details', report.id);
    } catch (err) {
      setAssignError(friendlyReportError(err));
      setAssigningUid(null);
    }
  };

  return (
    <>
      <PageHeader title="Assign field repair"
        subtitle={`Choose a field employee for ${shortReportId(report.id)} · ${report.category || 'Report'} in ${report.locality || 'unknown locality'}.`} />
      <Panel title="Available field employees">
        {!assignable && (
          <>
            <p className="empty-state">
              This report is {statusLabel(report.status).toLowerCase()} and cannot be
              assigned{report.status === 'awaiting_verification'
                ? ' — verify the repair instead.' : '.'}
            </p>
            <div className="button-row">
              {report.status === 'awaiting_verification' && (
                <PrimaryButton onClick={() => go(navigate, 'verify-repair', report.id)}>
                  Verify repair
                </PrimaryButton>
              )}
              <GhostButton onClick={() => go(navigate, 'report-details', report.id)}>
                Back to report
              </GhostButton>
            </div>
          </>
        )}
        {assignable && (
          <>
            <SearchToolbar placeholder="Search employees"
              search={search} onSearch={setSearch}
              filter={department} onFilter={() => undefined}
              filterLabel="Department"
              filterOptions={[{ value: department, label: department }]} />
            {assignError && <p className="notice-error" role="alert">{assignError}</p>}
            <LiveState error={employeesError} loading={!employees && !employeesError}
              emptyText={employees && employees.length === 0
                ? `No field employees in ${department} yet. Ask the administrator to create `
                  + 'employee accounts in Staff & access, then they will appear here.'
                : employees && visibleEmployees.length === 0
                  ? 'No employees match this search.'
                  : undefined} />
            {visibleEmployees.length > 0 && (
              <DataTable
                columns={[
                  {
                    header: 'Employee',
                    render: (e) => (
                      <>
                        <strong>{e.name || '—'}</strong>
                        {!e.name && <small> · no profile name — cannot assign</small>}
                        {e.status !== 'active' && <small> · account not active — cannot assign</small>}
                      </>
                    ),
                  },
                  { header: 'Email', render: (e) => e.email || '—' },
                  { header: 'Active tasks', render: (e) => employeeLoad(reports, e.uid).active },
                  { header: 'Completed', render: (e) => employeeLoad(reports, e.uid).completed },
                  {
                    header: 'Assign',
                    render: (e) => (
                      <button type="button" className="btn-ghost"
                        disabled={assigningUid !== null || !e.name || e.status !== 'active'}
                        onClick={() => void assign(e)}>
                        {assigningUid === e.uid ? 'Assigning…' : 'Assign'}
                      </button>
                    ),
                  },
                ]}
                rows={visibleEmployees}
                footer={report.assignedEmployeeName
                  ? `Currently assigned to ${report.assignedEmployeeName}. Assigning again reassigns the repair.`
                  : 'Assigning sets the report to Assigned and notifies the field queue.'} />
            )}
            <div className="button-row">
              <GhostButton onClick={() => go(navigate, 'report-details', report.id)}>
                Back to report
              </GhostButton>
            </div>
          </>
        )}
      </Panel>
    </>
  );
}

export function MaintenanceMap({ navigate, profile }: PageProps) {
  const { data: reports, error } = useDepartmentReports(profile.department);
  const department = profile.department || 'Department';
  const groups = hotspots(reports ?? []);
  return (
    <>
      <PageHeader title="Maintenance map"
        subtitle={`Active issue groups across ${department} localities.`}
        action={<PrimaryButton onClick={() => go(navigate, 'reports')}>→ Open reports</PrimaryButton>} />
      <Panel title="Active groups by locality"
        subtitle={reports && groups.length > 0
          ? `Largest active group · ${groups[0].locality} (${groups[0].count} open reports)`
          : 'Open reports grouped by locality'}>
        <MapPanel tall reports={reports ?? []} />
      </Panel>
      <Panel title="Hotspots">
        <LiveState error={error} loading={!reports && !error}
          emptyText={reports && groups.length === 0
            ? 'No open reports — no active hotspots right now.'
            : undefined} />
        {groups.length > 0 && (
          <DataTable
            columns={[
              { header: 'Locality', render: (g) => <strong>{g.locality}</strong> },
              { header: 'Open reports', render: (g) => g.count },
              { header: 'Highest severity', render: (g) => formatSeverity(g.highest) },
            ]}
            rows={groups} />
        )}
      </Panel>
    </>
  );
}

export function Employees({ navigate, profile }: PageProps) {
  const { data: employees, error } = useDepartmentEmployees(profile.department);
  const { data: reports } = useDepartmentReports(profile.department);
  const [search, setSearch] = useState('');
  const department = profile.department || 'your department';
  const visible = (employees ?? []).filter((e) =>
    `${e.name} ${e.email}`.toLowerCase().includes(search.trim().toLowerCase()));
  return (
    <>
      <PageHeader title="Field employees"
        subtitle={`Field employees in ${department} and their current repair load.`} />
      <Panel title="Employee roster">
        <SearchToolbar placeholder="Search employees"
          search={search} onSearch={setSearch}
          filter={department} onFilter={() => undefined}
          filterLabel="Department"
          filterOptions={[{ value: department, label: department }]} />
        <LiveState error={error} loading={!employees && !error}
          emptyText={employees && employees.length === 0
            ? `No field employees in ${department} yet. Employee accounts are created by `
              + 'the administrator in Staff & access.'
            : employees && visible.length === 0
              ? 'No employees match this search.'
              : undefined} />
        {visible.length > 0 && (
          <DataTable
            columns={[
              { header: 'Employee', render: (e) => <strong>{e.name || '—'}</strong> },
              { header: 'Email', render: (e) => e.email || '—' },
              { header: 'Department', render: (e) => e.department || department },
              { header: 'Active tasks', render: (e) => employeeLoad(reports, e.uid).active },
              { header: 'Completed', render: (e) => employeeLoad(reports, e.uid).completed },
              { header: 'Status', render: () => <StatusPill status="Active" /> },
            ]}
            rows={visible}
            onRowClick={() => go(navigate, 'assignment')}
            footer={`${visible.length} of ${employees?.length ?? 0} field employees · accounts are created by the administrator in Staff & access`} />
        )}
      </Panel>
    </>
  );
}

export function VerificationQueue({ navigate, profile }: PageProps) {
  const { data: reports, error } = useDepartmentReports(profile.department);
  const [search, setSearch] = useState('');
  const queue = (reports ?? []).filter((r) =>
    r.status === 'awaiting_verification' && matchesSearch(r, search));
  const awaiting = countByStatus(reports ?? [], 'awaiting_verification');
  return (
    <>
      <PageHeader title="Repair verification"
        subtitle="Compare repair evidence before a report can close." />
      <Panel title="Verification queue">
        <SearchToolbar placeholder="Search reports"
          search={search} onSearch={setSearch}
          filter="awaiting_verification" onFilter={() => undefined}
          filterLabel="Status"
          filterOptions={[{ value: 'awaiting_verification', label: 'Awaiting verification' }]} />
        <LiveState error={error} loading={!reports && !error}
          emptyText={reports && awaiting === 0
            ? 'Nothing awaiting verification right now. Completed repairs will appear here.'
            : reports && queue.length === 0
              ? 'No reports match this search.'
              : undefined} />
        {queue.length > 0 && (
          <DataTable columns={reportColumns()} rows={queue}
            onRowClick={(r) => go(navigate, 'verify-repair', r.id)}
            footer={`${queue.length} reports awaiting verification`} />
        )}
      </Panel>
    </>
  );
}

export function VerifyRepair({ navigate, profile, id }: PageProps & { id?: string }) {
  const { data: report, error } = useReport(id);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState<'verify' | 'reject' | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);

  if (!report) {
    return (
      <>
        <PageHeader title="Verify repair"
          subtitle={error ? 'This report could not be loaded.'
            : id ? 'Loading report…' : 'Choose a report from the verification queue.'} />
        <Panel title="Decision">
          <LiveState error={error} loading={Boolean(id) && !error && report === undefined}
            emptyText={!error && report === null
              ? 'This report does not exist, or it belongs to another department.'
              : undefined} />
          <div className="button-row">
            <GhostButton onClick={() => go(navigate, 'verification')}>
              Back to verification queue
            </GhostButton>
          </div>
        </Panel>
      </>
    );
  }

  const decide = async (decision: 'verify' | 'reject') => {
    setActionError(null);
    if (decision === 'reject' && !note.trim()) {
      setActionError('Add a note explaining why the repair is being rejected, '
        + 'so the field team knows what to fix.');
      return;
    }
    setBusy(decision);
    try {
      if (decision === 'verify') {
        await verifyReport(report.id, officerName(profile), note);
      } else {
        await rejectReport(report.id, officerName(profile), note);
      }
      setNote('');
    } catch (err) {
      setActionError(friendlyReportError(err));
    } finally {
      setBusy(null);
    }
  };

  const awaiting = report.status === 'awaiting_verification';
  return (
    <>
      <PageHeader title="Verify repair"
        subtitle={`${shortReportId(report.id)} · ${report.category || 'Report'} in ${report.locality || 'unknown locality'} — compare before and after evidence.`} />
      <div className="split-1-1">
        <Panel title="Before">
          <Evidence report={report} />
        </Panel>
        <Panel title="After">
          <Evidence report={report} repaired />
        </Panel>
      </div>
      <Panel title="Decision">
        <Facts rows={[
          ['Status', <StatusPill status={statusLabel(report.status)} />],
          ['Severity', formatSeverity(report.severity)],
          ['Locality', report.locality || '—'],
          ['Assigned to', report.assignedEmployeeName || 'Not yet assigned'],
          ['Received', formatReceived(report.createdAt)],
        ]} />
        {awaiting ? (
          <form className="form-grid single" onSubmit={(e) => e.preventDefault()}>
            <label>Verification note
              <textarea rows={3} value={note} disabled={busy !== null}
                placeholder="Optional when verifying; required when rejecting — what still needs fixing?"
                onChange={(e) => setNote(e.target.value)} />
            </label>
            {actionError && <p className="notice-error" role="alert">{actionError}</p>}
            <div className="button-row">
              <button type="button" className="btn-primary" disabled={busy !== null}
                onClick={() => void decide('verify')}>
                {busy === 'verify' ? 'Verifying…' : 'Verify and close'}
              </button>
              <button type="button" className="btn-ghost" disabled={busy !== null}
                onClick={() => void decide('reject')}>
                {busy === 'reject' ? 'Rejecting…' : 'Reject — reopen report'}
              </button>
              <GhostButton onClick={() => go(navigate, 'verification')}>
                Back to verification queue
              </GhostButton>
            </div>
            <p className="muted">
              Verifying closes this report as verified. Rejecting reopens it so it
              can be assigned to a field employee again.
            </p>
          </form>
        ) : (
          <>
            <p className={report.status === 'verified' ? 'notice-success' : 'empty-state'}
              role="status">
              {report.status === 'verified'
                ? 'This repair has been verified and the report is closed.'
                : report.status === 'reopened'
                  ? 'This repair was rejected and the report has been reopened for reassignment.'
                  : `This report is ${statusLabel(report.status).toLowerCase()} and is not awaiting verification.`}
            </p>
            <div className="button-row">
              {report.status === 'reopened' && (
                <PrimaryButton onClick={() => go(navigate, 'assignment', report.id)}>
                  Assign field repair
                </PrimaryButton>
              )}
              <GhostButton onClick={() => go(navigate, 'verification')}>
                Back to verification queue
              </GhostButton>
              <GhostButton onClick={() => go(navigate, 'report-details', report.id)}>
                View report details
              </GhostButton>
            </div>
          </>
        )}
      </Panel>
      <Panel title="History">
        <HistoryTable report={report} />
      </Panel>
    </>
  );
}
