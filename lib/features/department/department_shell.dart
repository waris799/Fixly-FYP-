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

// ---------------------------------------------------------------------------
// Shared officer UI pieces (visual only — no workflow logic lives here).
// ---------------------------------------------------------------------------

({Color bg, Color fg}) _statusColors(ReportStatus status) => switch (status) {
  ReportStatus.submitted => (
    bg: const Color(0xFFFFF3D6),
    fg: const Color(0xFF8A5A00),
  ),
  ReportStatus.reopened => (bg: FixlyColors.blockedBg, fg: FixlyColors.rust),
  ReportStatus.assigned => (
    bg: const Color(0xFFE3ECFB),
    fg: const Color(0xFF2456A6),
  ),
  ReportStatus.inProgress => (
    bg: const Color(0xFFE7E4FB),
    fg: const Color(0xFF4B3FA0),
  ),
  ReportStatus.awaitingVerification => (
    bg: const Color(0xFFFFE9D2),
    fg: const Color(0xFF9A5200),
  ),
  ReportStatus.verified => (bg: FixlyColors.mint, fg: FixlyColors.green),
  _ => (bg: FixlyColors.mint, fg: FixlyColors.sub),
};

IconData _categoryIcon(String category) {
  final c = category.toLowerCase();
  if (c.contains('pothole') || c.contains('road')) return Icons.add_road;
  if (c.contains('garbage') ||
      c.contains('waste') ||
      c.contains('sanitation')) {
    return Icons.delete_outline;
  }
  if (c.contains('sewage') || c.contains('water') || c.contains('drain')) {
    return Icons.water_drop_outlined;
  }
  if (c.contains('light')) return Icons.lightbulb_outline;
  return Icons.report_problem_outlined;
}

class _StatusPill extends StatelessWidget {
  const _StatusPill(this.status);
  final ReportStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = _statusColors(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: colors.bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: colors.fg, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              status.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.fg,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.child,
  });
  final IconData icon;
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: FixlyColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: FixlyColors.mint,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 18, color: FixlyColors.green),
              ),
              const SizedBox(width: 10),
              Text(title, style: Theme.of(context).textTheme.titleMedium),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow(this.icon, this.text, {this.strong = false});
  final IconData icon;
  final String text;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: FixlyColors.green),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 15,
                fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
                color: FixlyColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner(this.message);
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: FixlyColors.amber,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: FixlyColors.rust),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(color: FixlyColors.rust, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
  if (parts.isEmpty) return '?';
  return parts.take(2).map((p) => p[0].toUpperCase()).join();
}

// ---------------------------------------------------------------------------
// Department dashboard
// ---------------------------------------------------------------------------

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

  bool get _valid =>
      widget.profile.role == UserRole.officer &&
      mobileDepartments.contains(widget.profile.department);

  @override
  void initState() {
    super.initState();
    if (_valid) {
      _reports = _cancellableBroadcast(_service.watchReports(widget.profile));
    }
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
        title: const Text(
          'Department dashboard',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: 'Sign out',
            onPressed: _signingOut ? null : _signOut,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: !_valid
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'No valid department is assigned to this officer account.',
                ),
              ),
            )
          : StreamBuilder<List<Report>>(
              stream: _reports,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _ErrorBanner(_errorMessage(snapshot.error)),
                          const SizedBox(height: 12),
                          FilledButton(
                            onPressed: () => setState(() {
                              _reports = _cancellableBroadcast(
                                _service.watchReports(widget.profile),
                              );
                            }),
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  );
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
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [FixlyColors.dark, FixlyColors.cardDark],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: FixlyColors.lime,
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: const Icon(
                                    Icons.apartment,
                                    color: FixlyColors.dark,
                                    size: 24,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        widget.profile.department!,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 22,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        '${widget.profile.name} · Department officer',
                                        style: const TextStyle(
                                          color: Color(0xFFB9CFC2),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 18),
                            Row(
                              children: [
                                Expanded(
                                  child: _Metric(
                                    label: 'Needs assignment',
                                    count:
                                        count(ReportStatus.submitted) +
                                        count(ReportStatus.reopened),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: _Metric(
                                    label: 'In progress',
                                    count: count(ReportStatus.inProgress),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: _Metric(
                                    label: 'Assigned',
                                    count: count(ReportStatus.assigned),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: _Metric(
                                    label: 'Awaiting verification',
                                    count: count(
                                      ReportStatus.awaitingVerification,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: _Metric(
                                    label: 'Verified',
                                    count: count(ReportStatus.verified),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                const Expanded(child: SizedBox()),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 22),
                      Text(
                        'Reports (${reports.length})',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          ChoiceChip(
                            label: const Text('All'),
                            selected: _filter == null,
                            onSelected: (_) => setState(() => _filter = null),
                          ),
                          for (final status in const [
                            ReportStatus.submitted,
                            ReportStatus.assigned,
                            ReportStatus.inProgress,
                            ReportStatus.awaitingVerification,
                            ReportStatus.verified,
                            ReportStatus.reopened,
                          ])
                            ChoiceChip(
                              label: Text(status.label),
                              selected: _filter == status,
                              onSelected: (_) =>
                                  setState(() => _filter = status),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (visible.isEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            vertical: 32,
                            horizontal: 16,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: FixlyColors.line),
                          ),
                          child: const Column(
                            children: [
                              Icon(
                                Icons.inbox_outlined,
                                size: 36,
                                color: FixlyColors.sub,
                              ),
                              SizedBox(height: 10),
                              Text(
                                'No reports match this view.',
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      for (final report in visible)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Material(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(20),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => DepartmentReportDetails(
                                    service: _service,
                                    officer: widget.profile,
                                    report: report,
                                  ),
                                ),
                              ),
                              child: Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: FixlyColors.line),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(11),
                                      decoration: BoxDecoration(
                                        color: FixlyColors.mint,
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: Icon(
                                        _categoryIcon(report.category),
                                        color: FixlyColors.green,
                                        size: 24,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            report.title,
                                            style: const TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.w800,
                                              color: FixlyColors.ink,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          _StatusPill(report.status),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              const Icon(
                                                Icons.place_outlined,
                                                size: 16,
                                                color: FixlyColors.sub,
                                              ),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  report.locationLabel,
                                                  style: const TextStyle(
                                                    color: FixlyColors.sub,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Row(
                                            children: [
                                              const Icon(
                                                Icons.engineering_outlined,
                                                size: 16,
                                                color: FixlyColors.sub,
                                              ),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  report.assignedEmployeeName ??
                                                      'Unassigned',
                                                  style: const TextStyle(
                                                    color: FixlyColors.sub,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    const Padding(
                                      padding: EdgeInsets.only(top: 14),
                                      child: Icon(
                                        Icons.chevron_right,
                                        color: FixlyColors.sub,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$count',
            style: const TextStyle(
              color: FixlyColors.lime,
              fontSize: 26,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            label,
            style: const TextStyle(color: Color(0xFFDCE9DF), fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Officer report details
// ---------------------------------------------------------------------------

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
  State<DepartmentReportDetails> createState() =>
      _DepartmentReportDetailsState();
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
      _employees = _cancellableBroadcast(
        widget.service.watchEmployees(widget.officer),
      );
    }
  }

  Future<void> _update(
    ReportStatus target, [
    DepartmentEmployee? employee,
  ]) async {
    if (_busy) return;
    // Web parity: reopening requires a nonblank note; verify optional.
    if (target == ReportStatus.reopened &&
        _noteController.text.trim().isEmpty) {
      setState(
        () => _error =
            'Add a note explaining why the repair is being rejected, '
            'so the field team knows what to fix.',
      );
      return;
    }
    if (_noteController.text.trim().length > 500) {
      setState(() => _error = 'Keep the note to 500 characters or fewer.');
      return;
    }
    final action = employee != null
        ? 'Assign to ${employee.name}'
        : target == ReportStatus.verified
        ? 'Verify repair'
        : 'Reopen report';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(action),
        content: Text('Apply this change to ${widget.report.title}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Confirm'),
          ),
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
        officer: widget.officer,
        report: widget.report,
        target: target,
        employee: employee,
        note: _noteController.text,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Report updated.')));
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
        body: const Center(
          child: Text('This report is outside your department.'),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(
          report.title,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Status hero
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [FixlyColors.dark, FixlyColors.cardDark],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: FixlyColors.lime,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(
                      _categoryIcon(report.category),
                      color: FixlyColors.dark,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          report.category,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Report ${report.shortId} · ${report.meta}',
                          style: const TextStyle(color: Color(0xFFB9CFC2)),
                        ),
                        const SizedBox(height: 10),
                        _StatusPill(report.status),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            _SectionCard(
              icon: Icons.place_outlined,
              title: 'Location & details',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow(
                    Icons.location_on_outlined,
                    report.locationLabel,
                    strong: true,
                  ),
                  if (report.coordinatesLabel != null)
                    _InfoRow(
                      Icons.my_location_outlined,
                      report.coordinatesLabel!,
                    ),
                  _InfoRow(Icons.schedule_outlined, report.meta),
                  const Divider(height: 22),
                  Text(
                    report.description ?? 'No description provided.',
                    style: const TextStyle(fontSize: 15, height: 1.4),
                  ),
                  const SizedBox(height: 8),
                  _InfoRow(
                    Icons.engineering_outlined,
                    'Assigned to: ${report.assignedEmployeeName ?? 'Unassigned'}',
                  ),
                ],
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 14),
              _ErrorBanner(_error!),
            ],
            if (_busy) ...[
              const SizedBox(height: 14),
              const LinearProgressIndicator(),
            ],
            if (_employees != null) ...[
              const SizedBox(height: 22),
              Text(
                'Assign field repair',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              const Text(
                'Pick a field worker from your department.',
                style: TextStyle(color: FixlyColors.sub),
              ),
              const SizedBox(height: 12),
              StreamBuilder<List<DepartmentEmployee>>(
                stream: _employees,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return _ErrorBanner(_errorMessage(snapshot.error));
                  }
                  if (!snapshot.hasData) return const LinearProgressIndicator();
                  final employees = snapshot.data!
                      .where(
                        (e) =>
                            e.department == widget.officer.department &&
                            e.name.trim().isNotEmpty,
                      )
                      .toList();
                  if (employees.isEmpty) {
                    return const Text(
                      'No active field employees in this department.',
                    );
                  }
                  return Column(
                    children: [
                      for (final employee in employees)
                        Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: FixlyColors.line),
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 22,
                                backgroundColor: FixlyColors.mint,
                                child: Text(
                                  _initials(employee.name),
                                  style: const TextStyle(
                                    color: FixlyColors.green,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      employee.name,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      employee.department,
                                      style: const TextStyle(
                                        color: FixlyColors.sub,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: FixlyColors.green,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                    vertical: 12,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                ),
                                onPressed: _busy
                                    ? null
                                    : () => _update(
                                        ReportStatus.assigned,
                                        employee,
                                      ),
                                child: const Text('Assign'),
                              ),
                            ],
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
            const SizedBox(height: 14),
            _SectionCard(
              icon: Icons.photo_camera_outlined,
              title: 'Evidence',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow(Icons.image_outlined, report.beforePhotoLabel),
                  if (report.photoHash != null && report.photoHash!.isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(
                        left: 28,
                        top: 4,
                        bottom: 4,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: FixlyColors.paper,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: FixlyColors.line),
                      ),
                      child: SelectableText(
                        'Photo hash: ${report.photoHash}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontFamily: 'monospace',
                          color: FixlyColors.sub,
                        ),
                      ),
                    ),
                  _InfoRow(
                    Icons.image_not_supported_outlined,
                    report.afterPhotoLabel,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Photos are not available for verification in the app yet.',
                    style: TextStyle(color: FixlyColors.sub, fontSize: 13),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            if (report.status == ReportStatus.awaitingVerification) ...[
              _SectionCard(
                icon: Icons.fact_check_outlined,
                title: 'Review repair',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: _noteController,
                      maxLength: 500,
                      maxLines: 3,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        labelText: 'Verification note',
                        hintText:
                            'Optional when verifying; required when '
                            'reopening \u2014 what still needs fixing?',
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: FixlyColors.green,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _busy
                          ? null
                          : () => _update(ReportStatus.verified),
                      icon: const Icon(Icons.verified_outlined),
                      label: const Text('Verify repair'),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: FixlyColors.rust,
                        side: const BorderSide(color: FixlyColors.rust),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _busy
                          ? null
                          : () => _update(ReportStatus.reopened),
                      icon: const Icon(Icons.replay_outlined),
                      label: const Text('Reopen report'),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 22),
            Text(
              'Report history',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            if (report.history.isEmpty) const Text('No history recorded.'),
            for (var i = 0; i < report.history.length; i++)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Column(
                      children: [
                        Container(
                          width: 12,
                          height: 12,
                          margin: const EdgeInsets.only(top: 4),
                          decoration: BoxDecoration(
                            color: _statusColors(report.history[i].status).fg,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                        ),
                        if (i != report.history.length - 1)
                          Expanded(
                            child: Container(width: 2, color: FixlyColors.line),
                          ),
                      ],
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              report.history[i].status.label,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                if (report.history[i].by != null)
                                  report.history[i].by!,
                                if (report.history[i].at != null)
                                  formatCapturedLabel(report.history[i].at!),
                                if (report.history[i].note != null)
                                  report.history[i].note!,
                              ].join(' · '),
                              style: const TextStyle(color: FixlyColors.sub),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
