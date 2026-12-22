import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../models/report.dart';
import '../../services/auth_service.dart';
import '../../services/department_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/report_service.dart';
import '../auth/auth_screens.dart';

String _errorMessage(Object? error) => error is ReportException
    ? error.message
    : 'Could not load or update live department data. Check your connection and permissions.';

/// Broadcast wrapper whose source subscription is cancelled when the
/// last listener leaves (navigate/retry/logout), instead of the
/// default asBroadcastStream behaviour of pausing it forever.
Stream<T> _cancellableBroadcast<T>(Stream<T> source) =>
    source.asBroadcastStream(
      onListen: (subscription) => subscription.resume(),
      onCancel: (subscription) => subscription.cancel(),
    );

class DepartmentShell extends StatefulWidget {
  const DepartmentShell({
    super.key,
    required this.authService,
    required this.profile,
    this.departmentService,
    this.reportService,
    this.locationService,
    this.localStore,
  });

  final AuthService authService;
  final AuthUserProfile profile;
  final DepartmentService? departmentService;
  final ReportService? reportService;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  State<DepartmentShell> createState() => _DepartmentShellState();
}

class _DepartmentShellState extends State<DepartmentShell> {
  late final DepartmentService _service =
      widget.departmentService ?? FirebaseDepartmentService();
  Stream<List<Report>>? _reports;
  ReportStatus? _filter;
  bool _signingOut = false;

  bool get _valid => widget.profile.role == UserRole.officer &&
      mobileDepartments.contains(widget.profile.department);

  @override
  void initState() {
    super.initState();
    if (_valid) _reports = _cancellableBroadcast(_service.watchReports(widget.profile));
  }

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    try {
      await widget.authService.signOut();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => SignInScreen(
            authService: widget.authService,
            departmentService: widget.departmentService,
            reportService: widget.reportService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ),
        (_) => false,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not sign out. Please try again.')),
      );
      setState(() => _signingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Department dashboard'),
        actions: [
          IconButton(
            tooltip: 'Sign out',
            onPressed: _signingOut ? null : _signOut,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: !_valid
          ? const Center(child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('No valid department is assigned to this officer account.'),
            ))
          : StreamBuilder<List<Report>>(
              stream: _reports,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_errorMessage(snapshot.error), textAlign: TextAlign.center),
                        TextButton(
                          onPressed: () => setState(() {
                            _reports = _cancellableBroadcast(_service.watchReports(widget.profile));
                          }),
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ));
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                // The service already queries the department; never render
                // a report with a mismatched department even if injected.
                final reports = snapshot.data!
                    .where((r) => r.department == widget.profile.department)
                    .toList();
                final visible = reports
                    .where((r) => _filter == null || r.status == _filter)
                    .toList();
                int count(ReportStatus status) =>
                    reports.where((r) => r.status == status).length;
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Card(
                      color: FixlyColors.dark,
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(widget.profile.department!, style: const TextStyle(
                              color: Colors.white, fontSize: 25, fontWeight: FontWeight.w800,
                            )),
                            const SizedBox(height: 6),
                            Text(widget.profile.name, style: const TextStyle(color: Colors.white)),
                            const SizedBox(height: 18),
                            Row(children: [
                              Expanded(child: _Metric(label: 'Needs assignment',
                                count: count(ReportStatus.submitted) + count(ReportStatus.reopened))),
                              Expanded(child: _Metric(label: 'In progress', count: count(ReportStatus.inProgress))),
                            ]),
                            const SizedBox(height: 12),
                            Row(children: [
                              Expanded(child: _Metric(label: 'Assigned', count: count(ReportStatus.assigned))),
                              Expanded(child: _Metric(label: 'Awaiting verification', count: count(ReportStatus.awaitingVerification))),
                            ]),
                            const SizedBox(height: 12),
                            _Metric(label: 'Verified', count: count(ReportStatus.verified)),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text('Reports (${reports.length})', style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        ChoiceChip(label: const Text('All'), selected: _filter == null,
                          onSelected: (_) => setState(() => _filter = null)),
                        for (final status in const [
                          ReportStatus.submitted, ReportStatus.assigned, ReportStatus.inProgress,
                          ReportStatus.awaitingVerification, ReportStatus.verified, ReportStatus.reopened,
                        ])
                          ChoiceChip(label: Text(status.label), selected: _filter == status,
                            onSelected: (_) => setState(() => _filter = status)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (visible.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Text('No reports match this view.', textAlign: TextAlign.center),
                      ),
                    for (final report in visible)
                      Card(
                        child: ListTile(
                          title: Text(report.title),
                          subtitle: Text('${report.locationLabel}\n${report.status.label} · ${report.assignedEmployeeName ?? 'Unassigned'}'),
                          isThreeLine: true,
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => DepartmentReportDetails(
                                service: _service,
                                officer: widget.profile,
                                report: report,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.count});
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$count', style: const TextStyle(
          color: FixlyColors.lime, fontSize: 28, fontWeight: FontWeight.w800,
        )),
        Text(label, style: const TextStyle(color: Colors.white)),
      ],
    );
  }
}

class DepartmentReportDetails extends StatefulWidget {
  const DepartmentReportDetails({
    super.key,
    required this.service,
    required this.officer,
    required this.report,
  });

  final DepartmentService service;
  final AuthUserProfile officer;
  final Report report;

  @override
  State<DepartmentReportDetails> createState() => _DepartmentReportDetailsState();
}

class _DepartmentReportDetailsState extends State<DepartmentReportDetails> {
  Stream<List<DepartmentEmployee>>? _employees;
  final _noteController = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (canAssignDepartmentReport(widget.report.status) &&
        widget.officer.role == UserRole.officer &&
        widget.report.department == widget.officer.department &&
        mobileDepartments.contains(widget.officer.department)) {
      _employees = _cancellableBroadcast(widget.service.watchEmployees(widget.officer));
    }
  }

  Future<void> _update(ReportStatus target, [DepartmentEmployee? employee]) async {
    if (_busy) return;
    // Web parity: reopening requires a nonblank note; verify optional.
    if (target == ReportStatus.reopened &&
        _noteController.text.trim().isEmpty) {
      setState(() => _error =
          'Add a note explaining why the repair is being rejected, '
          'so the field team knows what to fix.');
      return;
    }
    if (_noteController.text.trim().length > 500) {
      setState(() => _error = 'Keep the note to 500 characters or fewer.');
      return;
    }
    final action = employee != null ? 'Assign to ${employee.name}'
        : target == ReportStatus.verified ? 'Verify repair' : 'Reopen report';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(action),
        content: Text('Apply this change to ${widget.report.title}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.updateReport(
        officer: widget.officer, report: widget.report, target: target,
        employee: employee, note: _noteController.text,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Report updated.')),
      );
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _errorMessage(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = widget.report;
    if (widget.officer.role != UserRole.officer ||
        !mobileDepartments.contains(widget.officer.department) ||
        report.department != widget.officer.department) {
      return Scaffold(
        appBar: AppBar(title: const Text('Report unavailable')),
        body: const Center(child: Text('This report is outside your department.')),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(report.title)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(report.status.label, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          Text(report.locationLabel),
          if (report.coordinatesLabel != null) Text(report.coordinatesLabel!),
          Text(report.meta),
          const SizedBox(height: 12),
          Text(report.description ?? 'No description provided.'),
          const SizedBox(height: 12),
          Text('Assigned to: ${report.assignedEmployeeName ?? 'Unassigned'}'),
          const SizedBox(height: 12),
          Text(report.beforePhotoLabel),
          if (report.photoHash != null && report.photoHash!.isNotEmpty)
            Text('Photo hash: ${report.photoHash}',
                style: Theme.of(context).textTheme.bodySmall),
          Text(report.afterPhotoLabel),
          const Text('Photos are not available for verification in the app yet.'),
          const SizedBox(height: 20),
          if (_error != null) Text(_error!, style: const TextStyle(color: FixlyColors.rust)),
          if (_busy) const LinearProgressIndicator(),
          if (_employees != null) ...[
            Text('Assign field repair', style: Theme.of(context).textTheme.titleLarge),
            StreamBuilder<List<DepartmentEmployee>>(
              stream: _employees,
              builder: (context, snapshot) {
                if (snapshot.hasError) return Text(_errorMessage(snapshot.error));
                if (!snapshot.hasData) return const LinearProgressIndicator();
                final employees = snapshot.data!.where((e) =>
                    e.department == widget.officer.department && e.name.trim().isNotEmpty).toList();
                if (employees.isEmpty) return const Text('No active field employees in this department.');
                return Column(children: [
                  for (final employee in employees)
                    Card(
                      child: ListTile(
                        title: Text(employee.name),
                        trailing: FilledButton(
                          onPressed: _busy ? null : () => _update(ReportStatus.assigned, employee),
                          child: const Text('Assign'),
                        ),
                      ),
                    ),
                ]);
              },
            ),
          ],
          if (report.status == ReportStatus.awaitingVerification) ...[
            TextField(
              controller: _noteController,
              maxLength: 500,
              maxLines: 3,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Verification note',
                hintText: 'Optional when verifying; required when '
                    'reopening \u2014 what still needs fixing?',
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(onPressed: _busy ? null : () => _update(ReportStatus.verified),
              child: const Text('Verify repair')),
            OutlinedButton(onPressed: _busy ? null : () => _update(ReportStatus.reopened),
              child: const Text('Reopen report')),
          ],
          const SizedBox(height: 20),
          Text('Report history', style: Theme.of(context).textTheme.titleLarge),
          if (report.history.isEmpty) const Text('No history recorded.'),
          for (final entry in report.history)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(entry.status.label),
              subtitle: Text([
                if (entry.by != null) entry.by!,
                if (entry.at != null) formatCapturedLabel(entry.at!),
                if (entry.note != null) entry.note!,
              ].join(' · ')),
            ),
        ],
      ),
    );
  }
}
