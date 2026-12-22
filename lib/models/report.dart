// Report model shared by the mock interface states and the real
// Firestore reports flow (`lib/services/report_service.dart` maps
// `reports/{id}` documents onto [Report]).
//
// [ReportStatus.submitted], [ReportStatus.inProgress],
// [ReportStatus.awaitingVerification] and [ReportStatus.reopened] are
// the live lifecycle states stored in Firestore; `queued`, `inReview`
// and `syncBlocked` remain for the still-mock dashcam/offline states.

enum ReportStatus {
  queued,
  submitted,
  assigned,
  inProgress,
  awaitingVerification,
  verified,
  reopened,
  inReview,
  syncBlocked,
}

extension ReportStatusLabel on ReportStatus {
  String get label {
    switch (this) {
      case ReportStatus.queued:
        return 'Queued';
      case ReportStatus.submitted:
        return 'Submitted';
      case ReportStatus.assigned:
        return 'Assigned';
      case ReportStatus.inProgress:
        return 'In progress';
      case ReportStatus.awaitingVerification:
        return 'Awaiting verification';
      case ReportStatus.verified:
        return 'Verified';
      case ReportStatus.reopened:
        return 'Reopened';
      case ReportStatus.inReview:
        return 'In review';
      case ReportStatus.syncBlocked:
        return 'Sync blocked';
    }
  }

  /// Value written to Firestore `reports/{id}.status`, or null for the
  /// mock-only states that never reach the backend.
  String? get firestoreValue {
    switch (this) {
      case ReportStatus.submitted:
        return 'submitted';
      case ReportStatus.assigned:
        return 'assigned';
      case ReportStatus.inProgress:
        return 'in_progress';
      case ReportStatus.awaitingVerification:
        return 'awaiting_verification';
      case ReportStatus.verified:
        return 'verified';
      case ReportStatus.reopened:
        return 'reopened';
      case ReportStatus.queued:
      case ReportStatus.inReview:
      case ReportStatus.syncBlocked:
        return null;
    }
  }

  /// Tab buckets used on the My Reports screen
  /// (All / Active / Awaiting / Verified).
  String get tab {
    switch (this) {
      case ReportStatus.awaitingVerification:
        return 'Awaiting';
      case ReportStatus.verified:
        return 'Verified';
      case ReportStatus.queued:
      case ReportStatus.submitted:
      case ReportStatus.assigned:
      case ReportStatus.inProgress:
      case ReportStatus.reopened:
      case ReportStatus.inReview:
      case ReportStatus.syncBlocked:
        return 'Active';
    }
  }

  /// Tab buckets used on the employee Assigned tasks screen
  /// (Assigned / In progress / Completed).
  String get taskTab {
    switch (this) {
      case ReportStatus.inProgress:
      case ReportStatus.awaitingVerification:
        return 'In progress';
      case ReportStatus.verified:
        return 'Completed';
      case ReportStatus.queued:
      case ReportStatus.submitted:
      case ReportStatus.assigned:
      case ReportStatus.reopened:
      case ReportStatus.inReview:
      case ReportStatus.syncBlocked:
        return 'Assigned';
    }
  }
}

/// One entry of a report's Firestore `history` array.
class ReportHistoryEntry {
  const ReportHistoryEntry({required this.status, this.at, this.by, this.note});

  final ReportStatus status;
  final DateTime? at;

  /// Display name of whoever made the change (citizen or employee).
  final String? by;
  final String? note;
}

class Report {
  const Report({
    required this.id,
    required this.category,
    required this.capturedLabel,
    required this.source,
    required this.status,
    required this.locationLabel,
    this.severity,
    this.department,
    this.note,
    this.description,
    this.citizenId,
    this.citizenName,
    this.assignedEmployeeId,
    this.assignedEmployeeName,
    this.createdAt,
    this.updatedAt,
    this.history = const [],
    this.latitude,
    this.longitude,
    this.gpsAccuracyM,
    this.photoHash,
  });

  /// Firestore document id for real reports, wireframe id for mocks.
  final String id;
  final String category;
  final String capturedLabel;
  final String source; // Photo, Manual or Dashcam (display label)
  final ReportStatus status;

  /// Locality for real reports; locality + GPS note for mocks.
  final String locationLabel;

  /// 0-100, null while severity has not been scored yet.
  final int? severity;
  final String? department;
  final String? note;

  /// Citizen-written description (real reports only).
  final String? description;
  final String? citizenId;
  final String? citizenName;
  final String? assignedEmployeeId;
  final String? assignedEmployeeName;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final List<ReportHistoryEntry> history;

  /// Device GPS at capture time, when a fix was available. The
  /// citizen-editable locality text stays in [locationLabel]; these
  /// coordinates are the machine-readable position for routing and
  /// deduplication.
  final double? latitude;
  final double? longitude;
  final double? gpsAccuracyM;

  /// SHA-256 of the evidence photo kept on the device (Spark plan:
  /// no Storage upload, so `photoUrl` is null). Lets the backend
  /// deduplicate identical evidence later.
  final String? photoHash;

  bool get hasCoordinates => latitude != null && longitude != null;

  /// "31.5204, 74.3587 · GPS ±12 m", or null without a fix.
  String? get coordinatesLabel {
    if (!hasCoordinates) return null;
    final base =
        '${latitude!.toStringAsFixed(4)}, ${longitude!.toStringAsFixed(4)}';
    return gpsAccuracyM == null
        ? base
        : '$base \u00b7 GPS \u00b1${gpsAccuracyM!.round()} m';
  }

  /// Short human-facing form of [id]: mock ids are already short,
  /// Firestore ids are shown as their first six characters, uppercased.
  String get shortId => id.length <= 8 ? id : id.substring(0, 6).toUpperCase();

  /// Google Maps pin URL for the exact GPS position ONLY (T-25):
  /// coordinate pin, never a silent address search. Null without
  /// coordinates — the UI then labels the locality text as an
  /// address search, not a pin.
  String? get mapPinUrl {
    if (!hasCoordinates) return null;
    return 'https://www.google.com/maps/search/?api=1'
        '&query=$latitude,$longitude';
  }

  /// Honest photo-evidence labels (web parity, Department.tsx
  /// Evidence): photo storage is not connected, so no uploaded
  /// before/after image exists to verify against.
  String get beforePhotoLabel => photoHash != null && photoHash!.isNotEmpty
      ? 'Before photo: hash recorded \u00b7 image not uploaded yet'
      : 'Before photo: no photo attached yet \u00b7 image not uploaded';

  String get afterPhotoLabel =>
      'After photo: not uploaded yet \u2014 photo storage is not connected';

  String get title => '$category · $shortId';
  String get meta => '$capturedLabel · $source';
  String get severityLabel =>
      severity == null ? 'Severity pending' : 'Severity $severity/100';

  Report copyWith({ReportStatus? status, List<ReportHistoryEntry>? history}) {
    return Report(
      id: id,
      category: category,
      capturedLabel: capturedLabel,
      source: source,
      status: status ?? this.status,
      locationLabel: locationLabel,
      severity: severity,
      department: department,
      note: note,
      description: description,
      citizenId: citizenId,
      citizenName: citizenName,
      assignedEmployeeId: assignedEmployeeId,
      assignedEmployeeName: assignedEmployeeName,
      createdAt: createdAt,
      updatedAt: updatedAt,
      history: history ?? this.history,
      latitude: latitude,
      longitude: longitude,
      gpsAccuracyM: gpsAccuracyM,
      photoHash: photoHash,
    );
  }
}

const List<Report> mockReports = [
  Report(
    id: 'FL-1044',
    category: 'Pothole',
    capturedLabel: 'Today, 9:41 AM',
    source: 'Dashcam',
    status: ReportStatus.queued,
    locationLabel: 'Model Town, Lahore · GPS ±12 m',
    note: 'Waiting to sync. Fixly sends queued reports when you reconnect.',
  ),
  Report(
    id: 'FL-1043',
    category: 'Pothole',
    capturedLabel: 'Today, 9:38 AM',
    source: 'Dashcam',
    status: ReportStatus.assigned,
    locationLabel: 'Model Town, Lahore · GPS ±12 m',
    severity: 72,
    department: 'Roads Department',
    note:
        'Severity increased from 56 after 2 reports of this pothole '
        'were merged.',
  ),
  Report(
    id: 'OBS-2179',
    category: 'Pothole',
    capturedLabel: 'Today, 9:26 AM',
    source: 'Dashcam',
    status: ReportStatus.inReview,
    locationLabel: 'Garden Town, Lahore · GPS ±15 m',
    note:
        'One of two reviews complete. Fixly will show a severity score '
        'once both reviews approve the issue.',
  ),
  Report(
    id: 'FL-1038',
    category: 'Pothole',
    capturedLabel: 'Yesterday',
    source: 'Dashcam',
    status: ReportStatus.syncBlocked,
    locationLabel: 'Johar Town, Lahore · GPS ±18 m',
    note: 'Sign in again to sync. Your report is saved on this device.',
  ),
];
