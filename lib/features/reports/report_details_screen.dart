import 'package:flutter/material.dart';

import '../../models/report.dart';
import '../../services/auth_service.dart';
import '../../services/report_service.dart';
import '../../core/theme.dart';
import '../../widgets/fixly_widgets.dart';

/// Report details from a real Firestore report (or a mock report in
/// the interface states). Shows the history timeline when the report
/// has one, and — for the owning citizen when the repair is
/// `awaiting_verification` — Verify / Reopen actions that write the
/// new status plus a history entry through [ReportService].
class ReportDetailsScreen extends StatefulWidget {
  const ReportDetailsScreen({
    super.key,
    required this.report,
    this.reportService,
    this.profile,
  });

  final Report report;
  final ReportService? reportService;
  final AuthUserProfile? profile;

  @override
  State<ReportDetailsScreen> createState() => _ReportDetailsScreenState();
}

class _ReportDetailsScreenState extends State<ReportDetailsScreen> {
  late Report _report = widget.report;
  bool _busy = false;
  String? _error;

  bool get _canVerify =>
      widget.reportService != null &&
      widget.profile != null &&
      _report.status == ReportStatus.awaitingVerification;

  Future<void> _setStatus(ReportStatus status, String note) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final profile = widget.profile!;
      final by = profile.name.isEmpty ? profile.uid : profile.name;
      await widget.reportService!.updateStatus(
        id: _report.id,
        status: status,
        by: by,
        byUid: profile.uid,
        note: note,
      );
      if (!mounted) return;
      setState(() {
        _report = _report.copyWith(
          status: status,
          history: [
            ..._report.history,
            ReportHistoryEntry(
              status: status,
              at: DateTime.now(),
              by: by,
              note: note,
            ),
          ],
        );
      });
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

  String get _statusNote {
    if (_report.note != null) return _report.note!;
    return switch (_report.status) {
      ReportStatus.submitted =>
        'Routed to ${_report.department ?? 'the responsible department'}. '
            'Severity pending.',
      ReportStatus.assigned =>
        'Assigned to ${_report.assignedEmployeeName ?? 'a field employee'}.',
      ReportStatus.inProgress => 'Repair is in progress.',
      ReportStatus.awaitingVerification =>
        'The department says this is fixed. Please verify the repair.',
      ReportStatus.verified => 'You verified this repair. Thank you!',
      ReportStatus.reopened =>
        'Reopened for another look by '
            '${_report.department ?? 'the department'}.',
      ReportStatus.inReview =>
        'One of two reviews complete. Fixly will show a severity score '
            'once both reviews approve the issue.',
      ReportStatus.queued =>
        'Waiting to sync. Fixly sends queued reports when you reconnect.',
      ReportStatus.syncBlocked =>
        'Sign in again to sync. Your report is saved on this device.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final inReview = report.status == ReportStatus.inReview;
    return Scaffold(
      appBar: AppBar(title: const Text('Report details')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    report.category,
                    style: Theme.of(context).textTheme.headlineLarge,
                  ),
                ),
                Text(
                  report.shortId,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: FixlyColors.sub,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: StatusPill.forReport(report.status),
            ),
            const SizedBox(height: 20),
            const RoadPlaceholder(height: 220),
            const SizedBox(height: 12),
            Text(report.beforePhotoLabel),
            if (report.photoHash != null && report.photoHash!.isNotEmpty)
              Text('Photo hash: ${report.photoHash}',
                  style: Theme.of(context).textTheme.bodySmall),
            Text(report.afterPhotoLabel),
            const Text(
                'Photos are not available for verification in the app yet.'),
            const SizedBox(height: 20),
            DetailRow(
              icon: Icons.location_on_outlined,
              title: 'Approximate location',
              subtitle: report.coordinatesLabel == null
                  ? report.locationLabel
                  : '${report.locationLabel} · ${report.coordinatesLabel}',
            ),
            const SizedBox(height: 12),
            DetailRow(
              icon: Icons.schedule_outlined,
              title: 'Captured',
              subtitle: '${report.capturedLabel} · ${report.source}',
            ),
            if (report.description != null) ...[
              const SizedBox(height: 12),
              DetailRow(
                icon: Icons.notes_outlined,
                title: 'Description',
                subtitle: report.description!,
              ),
            ],
            const SizedBox(height: 20),
            if (report.severity != null)
              InfoBanner(
                title: 'Severity score · ${report.severity}/100',
                body: _statusNote,
                icon: Icons.bolt_outlined,
              )
            else
              InfoBanner(
                title: inReview
                    ? 'One of two reviews complete'
                    : report.status.label,
                body: _statusNote,
                icon: inReview ? Icons.schedule_outlined : Icons.cloud_outlined,
              ),
            if (report.department != null) ...[
              const SizedBox(height: 12),
              DetailRow(
                icon: Icons.check_circle_outline,
                title: report.department!,
                subtitle: report.assignedEmployeeName != null
                    ? 'Assigned to ${report.assignedEmployeeName}'
                    : report.createdAt != null
                    ? 'Routed automatically'
                    : 'Automatically assigned · 9:39 AM',
              ),
            ],
            if (report.history.isNotEmpty) ...[
              const SizedBox(height: 28),
              const Text(
                'History',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: FixlyColors.ink,
                ),
              ),
              const SizedBox(height: 14),
              for (final entry in report.history) ...[
                _HistoryRow(entry: entry),
                const SizedBox(height: 10),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              InfoBanner(
                title: 'Could not update report',
                body: _error!,
                icon: Icons.error_outline,
                warning: true,
              ),
            ],
            const SizedBox(height: 28),
            if (_canVerify) ...[
              PrimaryButton(
                label: _busy ? 'Updating…' : 'Verify repair',
                icon: Icons.verified_outlined,
                loading: _busy,
                onPressed: _busy
                    ? null
                    : () => _setStatus(
                        ReportStatus.verified,
                        'Citizen verified the repair',
                      ),
              ),
              const SizedBox(height: 12),
              SecondaryButton(
                label: 'Reopen report',
                onPressed: _busy
                    ? null
                    : () => _setStatus(
                        ReportStatus.reopened,
                        'Citizen reopened the report',
                      ),
              ),
            ],
            if (report.status == ReportStatus.syncBlocked)
              PrimaryButton(
                label: 'Sign in again to sync',
                onPressed: () => Navigator.of(context).pop(),
              ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.entry});

  final ReportHistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final details = [
      if (entry.at != null) formatCapturedLabel(entry.at!),
      if (entry.by != null) entry.by!,
      if (entry.note != null) entry.note!,
    ].join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 12,
          height: 12,
          margin: const EdgeInsets.only(top: 5),
          decoration: const BoxDecoration(
            color: FixlyColors.green,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.status.label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: FixlyColors.ink,
                ),
              ),
              if (details.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  details,
                  style: const TextStyle(fontSize: 13, color: FixlyColors.sub),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
