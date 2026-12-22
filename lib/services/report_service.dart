import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/report.dart';

/// Categories a citizen can report (photo AI review picker).
const List<String> reportCategories = [
  'Pothole',
  'Garbage',
  'Sewage leak',
  'Streetlight',
];

/// Auto-routing: category -> responsible department. Pure and unit
/// tested. Unknown categories fall back to Municipal Services so a
/// report is never lost because of a new category string.
String departmentForCategory(String category) {
  return switch (category) {
    'Pothole' => 'Roads Department',
    'Garbage' => 'Sanitation',
    'Streetlight' => 'Street Lighting',
    'Sewage leak' => 'Water & Sewerage',
    _ => 'Municipal Services',
  };
}

/// One live locality routing rule (`routingRules/{id}`, managed by the
/// admin in the web panel). Pure value type so matching is unit tested
/// without Firestore.
class RoutingRule {
  const RoutingRule({
    required this.id,
    required this.locality,
    required this.category,
    required this.department,
    required this.priority,
    required this.active,
  });

  final String id;
  final String locality;
  final String category;
  final String department;

  /// 'High' | 'Normal' | 'Low'.
  final String priority;
  final bool active;

  factory RoutingRule.fromDoc(String id, Map<String, dynamic> data) {
    String text(Object? v) => v is String ? v : '';
    return RoutingRule(
      id: id,
      locality: text(data['locality']),
      category: text(data['category']),
      department: text(data['department']),
      priority: text(data['priority']).isEmpty
          ? 'Normal'
          : text(data['priority']),
      active: data['active'] == true,
    );
  }
}

/// Locality comparison key (T-25 successor, council Q1=A
/// area-first): ONLY the part before the first comma, trimmed and
/// lower-cased, with internal whitespace preserved. This is
/// Firestore-exact: rules compare `split(',')[0].trim().lower()`
/// and do not collapse spaces. Citizen input is canonicalized
/// before selection/storage, while a legacy rule stored with a
/// double space intentionally does not match, so the report falls
/// back to category routing instead of selecting a rule that
/// Firestore would deny at CREATE.
String normalizeLocality(String locality) =>
    locality.split(',').first.trim().toLowerCase();

/// Stored locality form: every comma segment trimmed and
/// single-spaced (case preserved, later empty segments dropped),
/// capped at the rules limit of 200 chars. The cap drops trailing
/// segments first and only hard-truncates when the area segment
/// alone exceeds the limit, so the routing key (first segment)
/// survives whenever it fits at all.
///
/// Leading-empty is explicit-reject, never promotion: when the
/// first comma segment is empty (", Sahiwal"), the area is
/// missing, so this returns '' instead of silently promoting the
/// second segment to the routing area. Callers must reject an
/// empty canonical locality (createReport does, terminally);
/// Firestore rules likewise deny a leading-comma locality, so
/// client and rules agree and no routed CREATE is denied late.
String canonicalLocality(String locality) {
  final rawSegments = locality.split(',');
  if (rawSegments.first.trim().isEmpty) return '';
  final segments = rawSegments
      .map((e) => e.trim().replaceAll(RegExp(r'\s+'), ' '))
      .where((e) => e.isNotEmpty)
      .toList();
  if (segments.isEmpty) return '';
  var result = segments.first;
  if (result.length > 200) return result.substring(0, 200).trim();
  for (final segment in segments.skip(1)) {
    final candidate = '$result, $segment';
    if (candidate.length > 200) break;
    result = candidate;
  }
  return result;
}

int _priorityRank(String priority) => switch (priority) {
  'High' => 0,
  'Normal' => 1,
  'Low' => 2,
  _ => 1,
};

/// The active rule routing [category] reports in [locality], or null
/// when none matches (the caller then falls back to
/// [departmentForCategory]). If several rules match, the highest
/// priority wins; ties keep the first, so the result is stable.
RoutingRule? selectRoutingRule(
  List<RoutingRule> rules, {
  required String locality,
  required String category,
}) {
  // First comma segment ONLY, exactly like firestore.rules
  // validRouting. Stored localities are area-first (exact street
  // detail follows the area), so the area rule matches and a
  // street-named rule can never hijack an area report.
  final key = normalizeLocality(canonicalLocality(locality));
  if (key.isEmpty) return null;
  RoutingRule? best;
  for (final rule in rules) {
    if (!rule.active || rule.category != category) continue;
    if (normalizeLocality(rule.locality) != key) continue;
    if (rule.department.isEmpty) continue;
    if (best == null ||
        _priorityRank(rule.priority) < _priorityRank(best.priority)) {
      best = rule;
    }
  }
  return best;
}

/// Firestore `status` value -> [ReportStatus]. Unknown or missing
/// values read as [ReportStatus.submitted] (the start of the
/// lifecycle) rather than crashing the list.
ReportStatus reportStatusFromValue(String? value) {
  return switch (value) {
    'assigned' => ReportStatus.assigned,
    'in_progress' => ReportStatus.inProgress,
    'awaiting_verification' => ReportStatus.awaitingVerification,
    'verified' => ReportStatus.verified,
    'reopened' => ReportStatus.reopened,
    _ => ReportStatus.submitted,
  };
}

/// Display label for a Firestore `source` value.
String reportSourceLabel(String? value) {
  return switch (value) {
    'photo' => 'Photo',
    'manual' => 'Manual',
    'dashcam' => 'Dashcam',
    null || '' => 'Photo',
    _ => value[0].toUpperCase() + value.substring(1),
  };
}

/// Short human-facing form of a report document id, e.g. for the
/// "Report sent" screen. Mirrors [Report.shortId].
String shortReportId(String id) =>
    id.length <= 8 ? id : id.substring(0, 6).toUpperCase();

const List<String> _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// "Today, 9:41 AM" / "Yesterday, 9:41 AM" / "17 Dec 2026, 9:41 PM".
/// Pure; [now] is injectable for tests.
String formatCapturedLabel(DateTime at, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  final local = at.toLocal();
  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  final amPm = local.hour < 12 ? 'AM' : 'PM';
  final time = '$hour12:$minute $amPm';
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(reference.year, reference.month, reference.day);
  if (day == today) return 'Today, $time';
  if (day == today.subtract(const Duration(days: 1))) {
    return 'Yesterday, $time';
  }
  return '${local.day} ${_months[local.month - 1]} ${local.year}, $time';
}

/// One `history` array entry as stored in Firestore. [at] is a client
/// timestamp because `FieldValue.serverTimestamp()` cannot be used
/// inside array elements.
Map<String, dynamic> buildHistoryEntry({
  required ReportStatus status,
  required String by,
  required String byUid,
  String? note,
  required DateTime now,
}) {
  return {
    'status': status.firestoreValue,
    'at': Timestamp.fromDate(now),
    'by': by,
    // Phase-2 rules pin history to the acting user: byUid must equal
    // request.auth.uid, so entries cannot be forged for someone else.
    'byUid': byUid,
    'note': note,
  };
}

/// The full `reports/{id}` document for a new citizen report,
/// following the shared data model. Pure and unit tested; the real
/// service writes exactly this map.
Map<String, dynamic> buildReportDocument({
  required String citizenId,
  required String citizenName,
  required String category,
  required String locality,
  required String description,
  required String source,
  required DateTime now,
  double? latitude,
  double? longitude,
  double? gpsAccuracyM,
  DateTime? gpsCapturedAt,
  bool gpsMocked = false,
  bool localityVerified = false,
  String localitySource = 'citizen-text',
  List<String> gpsFlags = const [],
  String? photoHash,
  String? routedDepartment,
  String? routingRuleId,
  String? routingPriority,
}) {
  final timestamp = Timestamp.fromDate(now);
  return {
    'citizenId': citizenId,
    'citizenName': citizenName,
    'category': category,
    // Locality rule first (when one matched); otherwise the fixed
    // category -> department fallback.
    'department': routedDepartment ?? departmentForCategory(category),
    // Only present when a locality rule matched. Omitting them on the
    // category fallback keeps the document identical to the pre-routing
    // shape, so reports still submit before the updated Firestore
    // rules are published (the rule lookup itself is denied until
    // then, which also lands here).
    if (routingRuleId != null) 'routingRuleId': routingRuleId,
    if (routingPriority != null) 'routingPriority': routingPriority,
    // Canonical stored form: single-spaced segments, 200-char cap,
    // so the rules localityKey comparison matches normalizeLocality.
    'locality': canonicalLocality(locality),
    // Device GPS when a fix was available; null otherwise. The
    // locality text above stays citizen-editable either way.
    'latitude': latitude,
    'longitude': longitude,
    'gpsAccuracyM': gpsAccuracyM,
    'gpsCapturedAt': gpsCapturedAt == null
        ? null
        : Timestamp.fromDate(gpsCapturedAt),
    'gpsMocked': gpsMocked,
    'gpsFlags': gpsFlags,
    'localityVerified': localityVerified,
    'localitySource': localitySource,
    'description': description.trim(),
    'source': source,
    'status': ReportStatus.submitted.firestoreValue,
    'severity': null,
    'assignedEmployeeId': null,
    'assignedEmployeeName': null,
    'createdAt': timestamp,
    'updatedAt': timestamp,
    'history': [
      buildHistoryEntry(
        status: ReportStatus.submitted,
        by: citizenName.isEmpty ? citizenId : citizenName,
        byUid: citizenId,
        note: 'Report submitted',
        now: now,
      ),
    ],
    // Spark plan: no Firebase Storage, so photos are not uploaded
    // yet. The evidence stays on the device; its SHA-256 hash is
    // stored for later deduplication.
    'photoUrl': null,
    'photoHash': photoHash,
  };
}

DateTime? _dateFromValue(Object? value) {
  return switch (value) {
    Timestamp t => t.toDate(),
    DateTime d => d,
    num n => DateTime.fromMillisecondsSinceEpoch(n.toInt()),
    String s => DateTime.tryParse(s),
    _ => null,
  };
}

String? _stringOrNull(Object? value) {
  final text = value is String ? value.trim() : null;
  return (text == null || text.isEmpty) ? null : text;
}

/// Maps a `reports/{id}` document onto the UI [Report] model. Pure
/// and unit tested; tolerant of missing fields so one malformed
/// document cannot break the whole list.
Report reportFromDoc(String id, Map<String, dynamic> data, {DateTime? now}) {
  final createdAt = _dateFromValue(data['createdAt']);
  final severity = data['severity'];
  final history = <ReportHistoryEntry>[];
  final rawHistory = data['history'];
  if (rawHistory is List) {
    for (final entry in rawHistory) {
      if (entry is Map) {
        history.add(
          ReportHistoryEntry(
            status: reportStatusFromValue(entry['status'] as String?),
            at: _dateFromValue(entry['at']),
            by: _stringOrNull(entry['by']),
            note: _stringOrNull(entry['note']),
          ),
        );
      }
    }
  }
  return Report(
    id: id,
    category: _stringOrNull(data['category']) ?? 'Report',
    capturedLabel: createdAt == null
        ? 'Just now'
        : formatCapturedLabel(createdAt, now: now),
    source: reportSourceLabel(data['source'] as String?),
    status: reportStatusFromValue(data['status'] as String?),
    locationLabel: _stringOrNull(data['locality']) ?? 'Locality not set',
    severity: severity is num ? severity.round() : null,
    department: _stringOrNull(data['department']),
    description: _stringOrNull(data['description']),
    citizenId: _stringOrNull(data['citizenId']),
    citizenName: _stringOrNull(data['citizenName']),
    assignedEmployeeId: _stringOrNull(data['assignedEmployeeId']),
    assignedEmployeeName: _stringOrNull(data['assignedEmployeeName']),
    createdAt: createdAt,
    updatedAt: _dateFromValue(data['updatedAt']),
    history: history,
    latitude: (data['latitude'] as num?)?.toDouble(),
    longitude: (data['longitude'] as num?)?.toDouble(),
    gpsAccuracyM: (data['gpsAccuracyM'] as num?)?.toDouble(),
    photoHash: _stringOrNull(data['photoHash']),
  );
}

/// Newest first, client-side, so the `citizenId == uid` /
/// `assignedEmployeeId == uid` queries need no composite index.
/// Reports without a timestamp sort last. Pure and unit tested.
List<Report> sortReportsNewestFirst(List<Report> reports) {
  final sorted = [...reports];
  sorted.sort((a, b) {
    final aAt = a.createdAt;
    final bAt = b.createdAt;
    if (aAt == null && bAt == null) return a.id.compareTo(b.id);
    if (aAt == null) return 1;
    if (bAt == null) return -1;
    final byTime = bAt.compareTo(aAt);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  });
  return sorted;
}

/// Why a report write failed. Only [network] means "could not reach
/// Firestore" and may be queued for automatic resend; every other
/// kind (permission/rules, validation, auth) will fail identically
/// on retry, so it must be shown to the citizen as-is instead of
/// being disguised as "you are offline / reconnect".
enum ReportErrorKind { network, permission, other }

/// Classifies a Firestore error [code]. Pure and unit tested.
ReportErrorKind reportErrorKindForCode(String code) {
  return switch (code) {
    'unavailable' ||
    'deadline-exceeded' ||
    'cancelled' => ReportErrorKind.network,
    'permission-denied' || 'unauthenticated' => ReportErrorKind.permission,
    _ => ReportErrorKind.other,
  };
}

/// User-facing report failure. [message] is safe to show as-is.
class ReportException implements Exception {
  const ReportException(
    this.message, {
    this.terminal = false,
    this.kind = ReportErrorKind.other,
    this.code,
  });

  final String message;

  /// True when retrying can never succeed (e.g. the stable report id
  /// already exists with a different owner/payload). The offline
  /// outbox stops automatic retries for terminal failures.
  final bool terminal;

  final ReportErrorKind kind;

  /// Raw Firestore error code, when the failure came from Firestore.
  final String? code;

  /// True only for a reachability failure that is worth queueing in
  /// the offline outbox and resending automatically on reconnect.
  bool get queueableOffline => kind == ReportErrorKind.network && !terminal;

  @override
  String toString() => message;
}

/// Friendly UI message for a Firestore error [code]. Pure and unit
/// tested.
String friendlyReportError(String code) {
  return switch (code) {
    'unavailable' || 'deadline-exceeded' =>
      'Network error. Check your connection and try again.',
    'permission-denied' =>
      'Your account does not have permission to do that. '
          'Contact support or your department administrator.',
    'unauthenticated' => 'Your session has expired. Sign in again.',
    'invalid-argument' || 'failed-precondition' =>
      'This report could not be accepted. Check the details and try again.',
    'not-found' => 'This report no longer exists.',
    _ => 'Something went wrong. Please try again.',
  };
}

/// Citizen-owned payload fields compared when a stable report id is
/// replayed. Routing-derived fields (department/routingRule*),
/// lifecycle fields (status/assignment/severity) and timestamps are
/// excluded: routing rules may change between attempts and the
/// report may already have progressed after a lost acknowledgement.
const List<String> reportPayloadFields = [
  'citizenId',
  'citizenName',
  'category',
  'locality',
  'description',
  'source',
  'latitude',
  'longitude',
  'gpsAccuracyM',
  'gpsCapturedAt',
  'gpsMocked',
  'localityVerified',
  'localitySource',
  'gpsFlags',
  'photoHash',
  'photoUrl',
];

/// Pre-leading-empty-fix canonical form, which dropped empty
/// segments anywhere and so promoted ", Sahiwal" to "Sahiwal".
/// Used ONLY for the narrow old-id replay comparison below; new
/// writes never use it.
String _legacyPromotedLocality(String locality) {
  final segments = locality
      .split(',')
      .map((e) => e.trim().replaceAll(RegExp(r'\s+'), ' '))
      .where((e) => e.isNotEmpty)
      .toList();
  return segments.isEmpty ? '' : canonicalLocality(segments.join(', '));
}

/// True when [existing] is the same citizen report as [document]
/// (same owner and payload), so a replayed create is a success
/// without writing. Pure and unit tested.
///
/// Locality is the one narrow exception to exact comparison: a
/// report first written before T-25 canonicalization may be stored
/// with raw spacing (double spaces, padded/empty segments) while
/// the replayed document carries [canonicalLocality] of the same
/// queued input. Comparing canonical forms keeps that lost-ack
/// replay a success instead of a false terminal id collision.
/// The leading-empty legacy-promotion case is handled narrowly
/// via [rawLocality] below. Every other payload field still
/// compares exactly, and a genuinely different locality still
/// mismatches.
bool reportPayloadMatches(
  Map<String, dynamic> existing,
  Map<String, dynamic> document, {
  String? rawLocality,
}) {
  for (final field in reportPayloadFields) {
    final a = existing[field];
    final b = document[field];
    if (field == 'locality' && a is String && b is String) {
      final stored = canonicalLocality(a);
      final queued = canonicalLocality(b);
      if (stored.isNotEmpty && stored == queued) continue;
      // Narrow old-id replay: the first write may have stored the
      // legacy-promoted locality ("Sahiwal") for a queued input
      // whose area segment was empty (", Sahiwal"), while the
      // replay document now canonicalizes that input to ''.
      // Also accept an exact old raw leading-empty locality.
      // Two empty canonical values alone never match: a stored
      // ", Sahiwal" must not acknowledge a queued ", Lahore".
      final raw = rawLocality;
      if (raw == null ||
          queued.isNotEmpty ||
          canonicalLocality(raw).isNotEmpty) {
        return false;
      }
      if (a == raw) continue;
      final promoted = _legacyPromotedLocality(raw);
      if (promoted.isNotEmpty && stored == promoted) continue;
      return false;
    } else if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
    } else if (a != b) {
      return false;
    }
  }
  return true;
}

/// Idempotent create core, run inside a Firestore transaction by
/// [FirebaseReportService]: create when absent; when present with
/// the same owner+payload, succeed without writing (lost-ack
/// replay); when present with a different owner/payload, fail
/// terminally (id collision) and never overwrite.
Future<void> runIdempotentCreate({
  required Future<Map<String, dynamic>?> Function() readExisting,
  required void Function() write,
  required Map<String, dynamic> document,
  String? rawLocality,
}) async {
  final existing = await readExisting();
  if (existing == null) {
    // Explicit-reject: never write a report whose canonical
    // locality is empty (blank or leading-empty area segment).
    // Firestore rules would deny it; failing terminally here
    // stops the offline outbox retrying an unfixable payload.
    final locality = document['locality'];
    if (locality is! String || canonicalLocality(locality).isEmpty) {
      throw const ReportException(
        'Enter the area first in the locality '
        '(for example "Model Town, Lahore") and try again.',
        terminal: true,
      );
    }
    write();
    return;
  }
  if (reportPayloadMatches(existing, document, rawLocality: rawLocality)) {
    return;
  }
  throw const ReportException(
    'This report id already exists with different details. '
    'Please submit the report again.',
    terminal: true,
  );
}

/// Report operations the screens depend on.
///
/// Screens take an optional [ReportService] plus the signed-in
/// profile; the real app injects [FirebaseReportService] from
/// `main()`, tests inject a fake, and screens pumped without either
/// (screenshots, mock states) keep showing mock data and never touch
/// Firebase — the same pattern as `AuthService`.
abstract class ReportService {
  /// Creates a report routed by the active locality + category rule
  /// when one matches, otherwise to the category's department, and
  /// returns the new document id. [source] is `photo`, `manual` or
  /// `dashcam`. Coordinates/photo hash are attached when available.
  ///
  /// [reportId] sets the document id explicitly. Callers generate
  /// one stable id before the first submit and carry it into the
  /// offline queue on failure, so a lost acknowledgement replays
  /// against the same document instead of duplicating the report.
  Future<String> createReport({
    required String citizenId,
    required String citizenName,
    required String category,
    required String locality,
    required String description,
    required String source,
    double? latitude,
    double? longitude,
    double? gpsAccuracyM,
    DateTime? gpsCapturedAt,
    bool gpsMocked = false,
    bool localityVerified = false,
    String localitySource = 'citizen-text',
    List<String> gpsFlags = const [],
    String? photoHash,
    String? reportId,
  });

  /// Live reports filed by [uid], newest first.
  Stream<List<Report>> watchMyReports(String uid);

  /// Live reports assigned to employee [uid], newest first.
  Stream<List<Report>> watchEmployeeTasks(String uid);

  /// Moves report [id] to [status], appending a history entry
  /// ([by] is the display name of whoever made the change) and
  /// refreshing `updatedAt`.
  Future<void> updateStatus({
    required String id,
    required ReportStatus status,
    required String by,
    required String byUid,
    String? note,
  });
}

/// Real implementation backed by Cloud Firestore (project
/// fixly-691c0, Spark plan: Firestore only, no Storage/Functions).
///
/// Constructing it does not touch Firebase: the SDK singleton is
/// resolved lazily inside each call.
/// Upper bound for one report submission attempt before it is
/// treated as a (queueable) network failure.
const Duration submitTimeout = Duration(seconds: 20);

class FirebaseReportService implements ReportService {
  FirebaseReportService({FirebaseFirestore? firestore})
    : _firestoreOverride = firestore;

  final FirebaseFirestore? _firestoreOverride;

  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _reports =>
      _firestore.collection('reports');

  /// Active locality rule for this submission, or null to fall back to
  /// category routing. Best effort: rules not published yet, offline,
  /// or any Firestore error must never block a citizen report, so
  /// every failure reads as "no rule".
  Future<RoutingRule?> _lookupRoutingRule({
    required String locality,
    required String category,
  }) async {
    try {
      final snapshot = await _firestore
          .collection('routingRules')
          .where('category', isEqualTo: category)
          .where('active', isEqualTo: true)
          .get()
          .timeout(const Duration(seconds: 3));
      return selectRoutingRule(
        [
          for (final doc in snapshot.docs)
            RoutingRule.fromDoc(doc.id, doc.data()),
        ],
        locality: locality,
        category: category,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> createReport({
    required String citizenId,
    required String citizenName,
    required String category,
    required String locality,
    required String description,
    required String source,
    double? latitude,
    double? longitude,
    double? gpsAccuracyM,
    DateTime? gpsCapturedAt,
    bool gpsMocked = false,
    bool localityVerified = false,
    String localitySource = 'citizen-text',
    List<String> gpsFlags = const [],
    String? photoHash,
    String? reportId,
  }) async {
    // Canonicalize once; a blank/leading-empty area is rejected
    // explicitly instead of promoting the next segment. With a
    // stable reportId the transaction still runs so a lost-ack
    // old-id replay can succeed without writing (runIdempotentCreate
    // terminally rejects only when no such document exists).
    final canonical = canonicalLocality(locality);
    if (canonical.isEmpty && reportId == null) {
      throw const ReportException(
        'Enter the area first in the locality '
        '(for example "Model Town, Lahore") and try again.',
        terminal: true,
      );
    }
    try {
      final rule = await _lookupRoutingRule(
        locality: canonical,
        category: category,
      );
      final document = buildReportDocument(
        citizenId: citizenId,
        citizenName: citizenName,
        category: category,
        locality: locality,
        description: description,
        source: source,
        now: DateTime.now(),
        latitude: latitude,
        longitude: longitude,
        gpsAccuracyM: gpsAccuracyM,
        gpsCapturedAt: gpsCapturedAt,
        gpsMocked: gpsMocked,
        localityVerified: localityVerified,
        localitySource: localitySource,
        gpsFlags: gpsFlags,
        photoHash: photoHash,
        routedDepartment: rule?.department,
        routingRuleId: rule?.id,
        routingPriority: rule?.priority,
      );
      if (reportId == null) {
        final doc = await _reports.add(document).timeout(submitTimeout);
        return doc.id;
      }
      // Create-if-absent transaction: a plain set() retry would be
      // an update, which the phase-2 rules reject, and could reset
      // status/history. If the document already exists (the first
      // write succeeded but its acknowledgement was lost), verify
      // owner+payload and succeed without writing; a mismatch is a
      // terminal id collision.
      final ref = _reports.doc(reportId);
      // Transactions do not queue locally like a plain set(): offline
      // or on a dead network they fail/hang, so bound the wait. The
      // stable reportId makes a timed-out attempt safe to replay
      // from the offline outbox without duplicating the report.
      await _firestore
          .runTransaction((transaction) async {
            await runIdempotentCreate(
              readExisting: () async {
                final snapshot = await transaction.get(ref);
                return snapshot.exists ? snapshot.data() : null;
              },
              write: () => transaction.set(ref, document),
              document: document,
              rawLocality: locality,
            );
          })
          .timeout(submitTimeout);
      return reportId;
    } on TimeoutException {
      throw const ReportException(
        'Network error. Check your connection and try again.',
        kind: ReportErrorKind.network,
        code: 'deadline-exceeded',
      );
    } on FirebaseException catch (e) {
      throw ReportException(
        friendlyReportError(e.code),
        kind: reportErrorKindForCode(e.code),
        code: e.code,
      );
    }
  }

  @override
  Stream<List<Report>> watchMyReports(String uid) {
    return _reports
        .where('citizenId', isEqualTo: uid)
        .snapshots()
        .map(
          (snapshot) => sortReportsNewestFirst([
            for (final doc in snapshot.docs) reportFromDoc(doc.id, doc.data()),
          ]),
        );
  }

  @override
  Stream<List<Report>> watchEmployeeTasks(String uid) {
    return _reports
        .where('assignedEmployeeId', isEqualTo: uid)
        .snapshots()
        .map(
          (snapshot) => sortReportsNewestFirst([
            for (final doc in snapshot.docs) reportFromDoc(doc.id, doc.data()),
          ]),
        );
  }

  @override
  Future<void> updateStatus({
    required String id,
    required ReportStatus status,
    required String by,
    required String byUid,
    String? note,
  }) async {
    final value = status.firestoreValue;
    if (value == null) {
      throw const ReportException('That status cannot be saved.');
    }
    final now = DateTime.now();
    try {
      await _reports.doc(id).update({
        'status': value,
        // Rules require updatedAt == request.time on updates.
        'updatedAt': FieldValue.serverTimestamp(),
        'history': FieldValue.arrayUnion([
          buildHistoryEntry(
            status: status,
            by: by,
            byUid: byUid,
            note: note,
            now: now,
          ),
        ]),
      });
    } on FirebaseException catch (e) {
      throw ReportException(
        friendlyReportError(e.code),
        kind: reportErrorKindForCode(e.code),
        code: e.code,
      );
    }
  }
}
