import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/repair_task.dart';
import '../../models/report.dart';
import '../../services/auth_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/report_service.dart';
import '../../core/theme.dart';
import '../../widgets/fixly_widgets.dart';
import '../auth/auth_screens.dart';

/// Employee shell with Tasks / Account bottom navigation.
class EmployeeShell extends StatefulWidget {
  const EmployeeShell({
    super.key,
    this.authService,
    this.profile,
    this.reportService,
    this.locationService,
    this.localStore,
  });

  final AuthService? authService;
  final AuthUserProfile? profile;

  /// When injected with [profile], tasks are live reports assigned
  /// to this employee; otherwise the shell shows mock tasks.
  final ReportService? reportService;
  final LocationService? locationService;

  /// Retained repair-proof evidence (live app).
  final LocalStore? localStore;

  @override
  State<EmployeeShell> createState() => _EmployeeShellState();
}

class _EmployeeShellState extends State<EmployeeShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          EmployeeTasksScreen(
            reportService: widget.reportService,
            profile: widget.profile,
            localStore: widget.localStore,
          ),
          EmployeeAccountScreen(
            authService: widget.authService,
            profile: widget.profile,
            reportService: widget.reportService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.assignment_outlined),
            selectedIcon: Icon(Icons.assignment),
            label: 'Tasks',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Account',
          ),
        ],
      ),
    );
  }
}

/// Why the employee task list failed to load, as far as the client
/// can tell. S6: Mahad's iQOO screenshots showed every tab as the
/// same generic "Tasks unavailable", which hid whether the cause
/// was live-rules permission, a missing index, network, or a
/// decoder failure on a legacy document.
enum EmployeeTasksErrorKind { permission, indexMissing, network, data, unknown }

/// User-facing + diagnostic description of a task-load failure.
/// Pure value type; see [describeEmployeeTasksError].
class EmployeeTasksErrorInfo {
  const EmployeeTasksErrorInfo({
    required this.kind,
    required this.message,
    this.code,
  });

  final EmployeeTasksErrorKind kind;

  /// Actionable text safe to show the employee.
  final String message;

  /// Raw Firestore/Firebase error code when available
  /// (e.g. `permission-denied`), shown in a small diagnostic line
  /// so a screenshot identifies the failure class.
  final String? code;

  /// One-line diagnostic for the UI debug line and logs.
  String get diagnostic =>
      'Diagnostic: ${kind.name}${code == null ? '' : ' · $code'}';
}

EmployeeTasksErrorInfo _infoForCode(String code) {
  return switch (code) {
    'permission-denied' => const EmployeeTasksErrorInfo(
      kind: EmployeeTasksErrorKind.permission,
      code: 'permission-denied',
      message:
          'Your account does not have permission to load assigned '
          'tasks. Ask your department administrator to check your '
          'employee access, then try again.',
    ),
    'unauthenticated' => const EmployeeTasksErrorInfo(
      kind: EmployeeTasksErrorKind.permission,
      code: 'unauthenticated',
      message: 'Your session has expired. Sign in again.',
    ),
    'failed-precondition' => const EmployeeTasksErrorInfo(
      kind: EmployeeTasksErrorKind.indexMissing,
      code: 'failed-precondition',
      message:
          'The task list needs database setup (such as an index) '
          'that is not ready yet. Share the diagnostic code below '
          'with your administrator, then try again.',
    ),
    'unavailable' ||
    'deadline-exceeded' ||
    'cancelled' => EmployeeTasksErrorInfo(
      kind: EmployeeTasksErrorKind.network,
      code: code,
      message:
          'Could not reach the server. Check your connection '
          'and try again.',
    ),
    _ => EmployeeTasksErrorInfo(
      kind: EmployeeTasksErrorKind.unknown,
      code: code,
      message:
          'Could not load your tasks. Try again, and share the '
          'diagnostic code below with your administrator if it '
          'keeps happening.',
    ),
  };
}

/// Maps a task-stream [error] to an honest, actionable description.
/// Pure and unit tested. Decoder/type failures (bad casts in
/// `reportFromDoc` on legacy documents) are distinguished from
/// permission/index/network failures where the client can tell.
EmployeeTasksErrorInfo describeEmployeeTasksError(Object error) {
  if (error is FirebaseException) return _infoForCode(error.code);
  if (error is ReportException) {
    final code = error.code;
    if (code != null) return _infoForCode(code);
    return EmployeeTasksErrorInfo(
      kind: switch (error.kind) {
        ReportErrorKind.permission => EmployeeTasksErrorKind.permission,
        ReportErrorKind.network => EmployeeTasksErrorKind.network,
        ReportErrorKind.other => EmployeeTasksErrorKind.unknown,
      },
      message: error.message,
    );
  }
  if (error is TypeError || error is FormatException) {
    return const EmployeeTasksErrorInfo(
      kind: EmployeeTasksErrorKind.data,
      message:
          'Some assigned task data could not be read. Retrying may '
          'not fix this; share the diagnostic below with your '
          'administrator.',
    );
  }
  return const EmployeeTasksErrorInfo(
    kind: EmployeeTasksErrorKind.unknown,
    message:
        'Could not load your tasks. Try again, and share the '
        'diagnostic below with your administrator if it keeps '
        'happening.',
  );
}

/// Honest per-tab empty message: shown only when the task stream
/// succeeded and that tab genuinely has no tasks. Pure.
String employeeTasksEmptyMessage(String tab) {
  return switch (tab) {
    'In progress' => 'No tasks in progress.',
    'Completed' => 'No completed tasks yet.',
    _ => 'No assigned tasks yet.',
  };
}

class EmployeeTasksScreen extends StatefulWidget {
  const EmployeeTasksScreen({
    super.key,
    this.reportService,
    this.profile,
    this.localStore,
  });

  final ReportService? reportService;
  final AuthUserProfile? profile;
  final LocalStore? localStore;

  @override
  State<EmployeeTasksScreen> createState() => _EmployeeTasksScreenState();
}

class _EmployeeTasksScreenState extends State<EmployeeTasksScreen> {
  String _tab = 'Assigned';

  /// The live task stream, created once per subscription attempt
  /// (never in build). Retry replaces it, so StreamBuilder cancels
  /// the failed subscription and listens to a fresh one.
  Stream<List<Report>>? _tasksStream;

  /// 1-based subscription attempt; shown in diagnostics so a
  /// screenshot after Retry is distinguishable from the first load.
  int _attempt = 0;
  int _loggedErrorAttempt = 0;

  bool get _live => widget.reportService != null && widget.profile != null;

  @override
  void initState() {
    super.initState();
    if (_live) _subscribe();
  }

  @override
  void didUpdateWidget(EmployeeTasksScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reportService != widget.reportService ||
        oldWidget.profile?.uid != widget.profile?.uid) {
      _attempt = 0;
      _loggedErrorAttempt = 0;
      _tasksStream = null;
      if (_live) _subscribe();
    }
  }

  void _subscribe() {
    _attempt++;
    _tasksStream = widget.reportService!.watchEmployeeTasks(
      widget.profile!.uid,
    );
  }

  void _retry() {
    // Fresh stream = fresh Firestore listener, not a setState on
    // the same failed stream.
    setState(_subscribe);
  }

  @override
  Widget build(BuildContext context) {
    if (!_live) return _buildMock();
    return StreamBuilder<List<Report>>(
      stream: _tasksStream,
      builder: (context, snapshot) {
        // Waiting covers first load and the gap after Retry: the
        // previous error is retained in the snapshot while the new
        // subscription is pending, so check this before hasError.
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _buildLoading();
        }
        if (snapshot.hasError) {
          final info = describeEmployeeTasksError(snapshot.error!);
          if (_loggedErrorAttempt != _attempt) {
            _loggedErrorAttempt = _attempt;
            debugPrint(
              'EmployeeTasks load failed (attempt $_attempt): '
              '${info.diagnostic} · ${snapshot.error.runtimeType}',
            );
          }
          return _buildLive(const [], error: info);
        }
        if (!snapshot.hasData) return _buildLoading();
        return _buildLive(snapshot.data!);
      },
    );
  }

  Widget _buildLoading() {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          _header('Reports assigned to you'),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Column(
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text(
                  'Loading your tasks…',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: FixlyColors.sub),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const FixlyLogo(),
        const SizedBox(height: 28),
        SectionHeader(title: 'Assigned tasks', subtitle: subtitle),
        const SizedBox(height: 22),
        FixlyTabs(
          labels: const ['Assigned', 'In progress', 'Completed'],
          selected: _tab,
          onChanged: (tab) => setState(() => _tab = tab),
        ),
        const SizedBox(height: 18),
      ],
    );
  }

  Widget _empty() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Text(
        employeeTasksEmptyMessage(_tab),
        textAlign: TextAlign.center,
        style: const TextStyle(color: FixlyColors.sub),
      ),
    );
  }

  Widget _buildMock() {
    final tasks = mockTasks.where((t) => t.status.tab == _tab).toList();
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          _header('Roads Department'),
          if (tasks.isEmpty)
            _empty()
          else
            for (final task in tasks) ...[
              _TaskCard(
                title: '${task.title} · ${task.id}',
                locationLabel: task.locationLabel,
                pill: StatusPill.forTask(task.status),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => TaskDetailsScreen(task: task),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
            ],
        ],
      ),
    );
  }

  Widget _buildLive(List<Report> allTasks, {EmployeeTasksErrorInfo? error}) {
    final tasks = allTasks.where((r) => r.status.taskTab == _tab).toList();
    final department = allTasks.isEmpty ? null : allTasks.first.department;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          _header(department ?? 'Reports assigned to you'),
          if (error != null) ...[
            InfoBanner(
              title: 'Tasks unavailable',
              body: error.message,
              icon: Icons.error_outline,
              warning: true,
            ),
            const SizedBox(height: 8),
            Text(
              '${error.diagnostic} · attempt $_attempt',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: FixlyColors.sub),
            ),
            const SizedBox(height: 12),
            SecondaryButton(label: 'Try again', onPressed: _retry),
          ] else if (tasks.isEmpty)
            _empty()
          else
            for (final report in tasks) ...[
              _TaskCard(
                title:
                    'Repair ${report.category.toLowerCase()}'
                    ' · ${report.shortId}',
                locationLabel: report.locationLabel,
                pill: StatusPill.forReport(report.status),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => TaskDetailsScreen(
                        report: report,
                        reportService: widget.reportService,
                        profile: widget.profile,
                        localStore: widget.localStore,
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
            ],
        ],
      ),
    );
  }
}

class _TaskCard extends StatelessWidget {
  const _TaskCard({
    required this.title,
    required this.locationLabel,
    required this.pill,
    required this.onTap,
  });

  final String title;
  final String locationLabel;
  final StatusPill pill;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: FixlyColors.line),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(
                width: 84,
                child: RoadPlaceholder(height: 104, borderRadius: 16),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      locationLabel,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    pill,
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: FixlyColors.sub),
            ],
          ),
        ),
      ),
    );
  }
}

/// Task details with start-repair and repair-proof actions.
///
/// With a real [report] plus [reportService]/[profile], the actions
/// write status + history to Firestore: start repair ->
/// `in_progress`, attach a real repair-proof photo (kept on device
/// with its hash noted in history; Spark has no Storage) and submit
/// -> `awaiting_verification`. With a mock [task] the actions only
/// change local state, as in the interface build.
class TaskDetailsScreen extends StatefulWidget {
  const TaskDetailsScreen({
    super.key,
    this.task,
    this.report,
    this.reportService,
    this.profile,
    this.localStore,
  }) : assert(task != null || report != null);

  final RepairTask? task;
  final Report? report;
  final ReportService? reportService;
  final AuthUserProfile? profile;
  final LocalStore? localStore;

  @override
  State<TaskDetailsScreen> createState() => _TaskDetailsScreenState();
}

class _TaskDetailsScreenState extends State<TaskDetailsScreen> {
  late ReportStatus _status =
      widget.report?.status ??
      switch (widget.task!.status) {
        TaskStatus.assigned => ReportStatus.assigned,
        TaskStatus.inProgress => ReportStatus.inProgress,
        TaskStatus.awaitingVerification => ReportStatus.awaitingVerification,
        TaskStatus.verified => ReportStatus.verified,
      };
  bool _proofAttached = false;
  File? _proofFile;
  String? _proofHash;
  bool _busy = false;
  String? _error;

  bool get _live =>
      widget.report != null &&
      widget.reportService != null &&
      widget.profile != null;

  /// Attaches repair proof. Live mode picks a real photo (camera or
  /// gallery), retains it on device and hashes it; mock mode keeps
  /// the placeholder behaviour.
  Future<void> _attachProof() async {
    if (!_live) {
      setState(() => _proofAttached = true);
      return;
    }
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Take repair photo'),
              onTap: () => Navigator.of(sheetContext).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.of(sheetContext).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    try {
      final image = await ImagePicker().pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 1800,
      );
      if (image == null || !mounted) return;
      var path = image.path;
      String? hash;
      final store = widget.localStore;
      if (store != null) {
        path = await store.retainEvidence(path, 'proof-${widget.report!.id}');
        hash = await store.hashEvidence(path);
      }
      if (!mounted) return;
      setState(() {
        _proofAttached = true;
        _proofFile = File(path);
        _proofHash = hash;
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Could not attach proof: $e')));
      }
    }
  }

  String get _title {
    final report = widget.report;
    if (report != null) {
      return 'Repair ${report.category.toLowerCase()} · ${report.shortId}';
    }
    return '${widget.task!.title} · ${widget.task!.id}';
  }

  Future<void> _setStatus(ReportStatus status, String note) async {
    if (!_live) {
      setState(() => _status = status);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final profile = widget.profile!;
      await widget.reportService!.updateStatus(
        id: widget.report!.id,
        status: status,
        by: profile.name.isEmpty ? profile.uid : profile.name,
        byUid: profile.uid,
        note: note,
      );
      if (mounted) setState(() => _status = status);
    } on ReportException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = widget.report;
    final task = widget.task;
    final severity = report?.severity ?? task?.severity;
    final canStart =
        _status == ReportStatus.assigned ||
        _status == ReportStatus.submitted ||
        _status == ReportStatus.reopened;
    return Scaffold(
      appBar: AppBar(title: const Text('Task details')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(_title, style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: StatusPill.forReport(_status),
            ),
            const SizedBox(height: 20),
            // Exact place card: street address + GPS pin so the
            // field worker can navigate to the precise spot.
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFFE6F2E5),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.location_pin, color: Color(0xFF215A42)),
                      SizedBox(width: 8),
                      Text(
                        'Exact place',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    report?.locationLabel ?? task!.locationLabel,
                    style: const TextStyle(fontSize: 15),
                  ),
                  if (report?.coordinatesLabel != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Map pin (GPS): ${report!.coordinatesLabel}',
                      style: const TextStyle(color: Color(0xFF476457)),
                    ),
                  ] else ...[
                    const SizedBox(height: 4),
                    const Text(
                      'No GPS pin — address search only, '
                      'exact spot not pinned.',
                      style: TextStyle(color: Color(0xFF476457)),
                    ),
                  ],
                  if (report?.mapPinUrl != null) ...[
                    const SizedBox(height: 12),
                    PrimaryButton(
                      label: 'Open map pin',
                      icon: Icons.map_outlined,
                      onPressed: () async {
                        final uri = Uri.parse(report!.mapPinUrl!);
                        final ok = await launchUrl(
                          uri,
                          mode: LaunchMode.externalApplication,
                        );
                        if (!ok && mounted) {
                          setState(
                            () => _error =
                                'Could not open maps. Pin: '
                                '${report.coordinatesLabel ?? report.locationLabel}',
                          );
                        }
                      },
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),
            DetailRow(
              icon: Icons.location_on_outlined,
              title: 'Location',
              subtitle: report != null
                  ? '${report.locationLabel} · Report ${report.shortId}'
                  : '${task!.locationLabel} · Report ${task.reportId}',
            ),
            const SizedBox(height: 12),
            DetailRow(
              icon: Icons.bolt_outlined,
              title: severity == null
                  ? 'Severity pending'
                  : 'Severity $severity/100',
              subtitle: severity == null
                  ? 'This report has not been scored yet.'
                  : 'Merged citizen reports raised this score.',
            ),
            if (report?.description != null) ...[
              const SizedBox(height: 12),
              DetailRow(
                icon: Icons.notes_outlined,
                title: 'Citizen description',
                subtitle: report!.description!,
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              InfoBanner(
                title: 'Could not update task',
                body: _error!,
                icon: Icons.error_outline,
                warning: true,
              ),
            ],
            const SizedBox(height: 24),
            if (canStart)
              PrimaryButton(
                label: _busy ? 'Updating…' : 'Start repair',
                icon: Icons.construction_outlined,
                loading: _busy,
                onPressed: _busy
                    ? null
                    : () =>
                          _setStatus(ReportStatus.inProgress, 'Repair started'),
              ),
            if (_status == ReportStatus.inProgress) ...[
              const InfoBanner(
                title: 'Repair proof required',
                body:
                    'Attach an after-repair photo before this task can '
                    'be verified.',
                icon: Icons.photo_camera_outlined,
              ),
              const SizedBox(height: 16),
              if (_proofAttached) ...[
                if (_proofFile != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.file(
                      _proofFile!,
                      height: 180,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const RoadPlaceholder(
                        height: 180,
                        showPothole: false,
                        borderRadius: 20,
                      ),
                    ),
                  )
                else
                  const RoadPlaceholder(
                    height: 180,
                    showPothole: false,
                    borderRadius: 20,
                  ),
                const SizedBox(height: 16),
                PrimaryButton(
                  label: _busy ? 'Updating…' : 'Submit for verification',
                  icon: Icons.verified_outlined,
                  loading: _busy,
                  onPressed: _busy
                      ? null
                      : () => _setStatus(
                          ReportStatus.awaitingVerification,
                          _proofHash == null
                              ? 'Repair proof attached; '
                                    'awaiting verification'
                              : 'Repair proof attached '
                                    '(photo hash '
                                    '${_proofHash!.substring(0, 12)}); '
                                    'awaiting verification',
                        ),
                ),
              ] else
                PrimaryButton(
                  label: 'Attach repair proof',
                  icon: Icons.add_a_photo_outlined,
                  onPressed: _attachProof,
                ),
            ],
            if (_status == ReportStatus.awaitingVerification)
              const InfoBanner(
                title: 'Awaiting verification',
                body:
                    'The department and reporting citizen will confirm '
                    'the repair before this task closes.',
                icon: Icons.schedule_outlined,
              ),
            if (_status == ReportStatus.verified)
              const InfoBanner(
                title: 'Repair verified',
                body:
                    'This task is complete and the citizen confirmed '
                    'the fix.',
                icon: Icons.verified_outlined,
              ),
          ],
        ),
      ),
    );
  }
}

class EmployeeAccountScreen extends StatefulWidget {
  const EmployeeAccountScreen({
    super.key,
    this.authService,
    this.profile,
    this.reportService,
    this.locationService,
    this.localStore,
  });

  final AuthService? authService;
  final AuthUserProfile? profile;
  final ReportService? reportService;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  State<EmployeeAccountScreen> createState() => _EmployeeAccountScreenState();
}

class _EmployeeAccountScreenState extends State<EmployeeAccountScreen> {
  late final AuthService _auth = widget.authService ?? FirebaseAuthService();
  bool _busy = false;
  String? _error;

  Future<void> _signOut() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _auth.signOut();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => SignInScreen(
            authService: _auth,
            reportService: widget.reportService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ),
        (route) => false,
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const FixlyLogo(),
          const SizedBox(height: 28),
          SectionHeader(
            title: 'Account',
            subtitle: profile == null
                ? 'Field employee · Roads Department'
                : '${profile.name.isEmpty ? 'Field employee' : profile.name}'
                      ' · Employee',
          ),
          const SizedBox(height: 24),
          if (profile == null) ...[
            const DetailRow(
              icon: Icons.badge_outlined,
              title: 'Employee ID',
              subtitle: 'EMP-1042',
            ),
            const SizedBox(height: 12),
            const DetailRow(
              icon: Icons.apartment_outlined,
              title: 'Department',
              subtitle: 'Roads Department, Lahore',
            ),
          ] else
            DetailRow(
              icon: Icons.mail_outline,
              title: 'Email',
              subtitle: profile.email,
            ),
          const SizedBox(height: 28),
          if (_error != null) ...[
            InfoBanner(
              title: 'Could not sign out',
              body: _error!,
              icon: Icons.error_outline,
              warning: true,
            ),
            const SizedBox(height: 16),
          ],
          SecondaryButton(
            label: _busy ? 'Signing out…' : 'Sign out',
            loading: _busy,
            onPressed: _busy ? null : _signOut,
          ),
        ],
      ),
    );
  }
}
