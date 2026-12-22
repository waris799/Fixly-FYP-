import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'report_service.dart';

/// A citizen report that could not reach Firestore yet (offline or
/// network failure), queued on the device with its evidence file.
///
/// The [id] is generated on the device and used as the Firestore
/// document id when the queue flushes, so retrying a flush that
/// actually succeeded server-side overwrites the same document
/// instead of creating a duplicate.
/// Outbox state of a queued report. [failed] is terminal: automatic
/// flushes skip it (retry budget spent or a non-retryable error);
/// it stays visible so the citizen can retry manually or discard it.
enum PendingState { pending, failed }

/// Exponential backoff before retry number [attempts] (1-based count
/// of failures so far): 30s, 1m, 2m, 4m ... capped at 30 minutes.
/// Pure and unit tested.
Duration outboxBackoff(int attempts) {
  if (attempts <= 0) return Duration.zero;
  final seconds = 30 << (attempts - 1).clamp(0, 6);
  return Duration(seconds: seconds > 1800 ? 1800 : seconds);
}

/// Automatic retries stop after this many failed flush attempts.
const int outboxMaxAttempts = 8;

class PendingReport {
  const PendingReport({
    required this.id,
    required this.citizenId,
    required this.citizenName,
    required this.category,
    required this.locality,
    required this.description,
    required this.source,
    required this.createdAt,
    this.latitude,
    this.longitude,
    this.gpsAccuracyM,
    this.gpsCapturedAt,
    this.gpsMocked = false,
    this.localityVerified = false,
    this.localitySource = 'citizen-text',
    this.gpsFlags = const [],
    this.photoHash,
    this.evidencePath,
    this.attempts = 0,
    this.state = PendingState.pending,
    this.nextRetryAt,
    this.lastError,
    this.reviewed = false,
  });

  final String id;
  final String citizenId;
  final String citizenName;
  final String category;
  final String locality;
  final String description;

  /// Firestore source value: `photo`, `manual` or `dashcam`.
  final String source;
  final DateTime createdAt;
  final double? latitude;
  final double? longitude;
  final double? gpsAccuracyM;
  final DateTime? gpsCapturedAt;
  final bool gpsMocked;
  final bool localityVerified;
  final String localitySource;
  final List<String> gpsFlags;
  final String? photoHash;

  /// Retained evidence file on this device, when there is one.
  final String? evidencePath;

  /// Failed flush attempts so far (drives backoff/terminal state).
  final int attempts;
  final PendingState state;

  /// Earliest automatic retry; null means due now.
  final DateTime? nextRetryAt;
  final String? lastError;

  /// T-26 explicit citizen review/approval. Held dashcam drafts
  /// start unreviewed and can never auto-flush; the reviewed
  /// transition is persisted in the held store BEFORE the draft
  /// is enqueued into the outbox. Normal photo/manual enqueues
  /// are explicit sends, so they are stored reviewed.
  final bool reviewed;

  bool get isTerminal => state == PendingState.failed;

  PendingReport copyWith({
    int? attempts,
    PendingState? state,
    DateTime? nextRetryAt,
    String? lastError,
    bool? reviewed,
  }) => PendingReport(
    id: id,
    citizenId: citizenId,
    citizenName: citizenName,
    category: category,
    locality: locality,
    description: description,
    source: source,
    createdAt: createdAt,
    latitude: latitude,
    longitude: longitude,
    gpsAccuracyM: gpsAccuracyM,
    gpsCapturedAt: gpsCapturedAt,
    gpsMocked: gpsMocked,
    localityVerified: localityVerified,
    localitySource: localitySource,
    gpsFlags: gpsFlags,
    photoHash: photoHash,
    evidencePath: evidencePath,
    attempts: attempts ?? this.attempts,
    state: state ?? this.state,
    nextRetryAt: nextRetryAt ?? this.nextRetryAt,
    lastError: lastError ?? this.lastError,
    reviewed: reviewed ?? this.reviewed,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'citizenId': citizenId,
    'citizenName': citizenName,
    'category': category,
    'locality': locality,
    'description': description,
    'source': source,
    'createdAt': createdAt.toIso8601String(),
    'latitude': latitude,
    'longitude': longitude,
    'gpsAccuracyM': gpsAccuracyM,
    'gpsCapturedAt': gpsCapturedAt?.toIso8601String(),
    'gpsMocked': gpsMocked,
    'localityVerified': localityVerified,
    'localitySource': localitySource,
    'gpsFlags': gpsFlags,
    'photoHash': photoHash,
    'evidencePath': evidencePath,
    'attempts': attempts,
    'state': state.name,
    'nextRetryAt': nextRetryAt?.toIso8601String(),
    'lastError': lastError,
    'reviewed': reviewed,
  };

  factory PendingReport.fromJson(Map<String, dynamic> json) => PendingReport(
    id: json['id'] as String,
    citizenId: json['citizenId'] as String,
    citizenName: json['citizenName'] as String? ?? '',
    category: json['category'] as String,
    locality: json['locality'] as String? ?? '',
    description: json['description'] as String? ?? '',
    source: json['source'] as String? ?? 'photo',
    createdAt:
        DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now(),
    latitude: (json['latitude'] as num?)?.toDouble(),
    longitude: (json['longitude'] as num?)?.toDouble(),
    gpsAccuracyM: (json['gpsAccuracyM'] as num?)?.toDouble(),
    gpsCapturedAt: DateTime.tryParse(json['gpsCapturedAt'] as String? ?? ''),
    gpsMocked: json['gpsMocked'] as bool? ?? false,
    localityVerified: json['localityVerified'] as bool? ?? false,
    localitySource: json['localitySource'] as String? ?? 'citizen-text',
    gpsFlags:
        (json['gpsFlags'] as List?)?.whereType<String>().toList() ?? const [],
    photoHash: json['photoHash'] as String?,
    evidencePath: json['evidencePath'] as String?,
    attempts: (json['attempts'] as num?)?.toInt() ?? 0,
    state: json['state'] == 'failed'
        ? PendingState.failed
        : PendingState.pending,
    nextRetryAt: DateTime.tryParse(json['nextRetryAt'] as String? ?? ''),
    lastError: json['lastError'] as String?,
    // Legacy entries have no reviewed field: unreviewed, so a
    // legacy dashcam pending item is quarantined on initialize
    // instead of auto-flushing without proven review.
    reviewed: json['reviewed'] as bool? ?? false,
  );
}

/// On-device store: offline report queue plus retained evidence.
///
/// This is the team repo's local store narrowed to what the merged
/// app still needs locally. Accounts and reports live in Firebase
/// (project fixly-691c0); the device keeps only (a) reports queued
/// while offline, flushed to Firestore when the app next reaches it,
/// and (b) the evidence photos themselves, because the Spark plan
/// has no Firebase Storage to upload them to (`photoUrl` stays null,
/// the SHA-256 hash goes in the report document instead).
class LocalStore {
  LocalStore._();

  /// App-wide instance, initialized in `main()`.
  static final instance = LocalStore._();

  /// Test instance with injected storage; call [initialize] on it.
  factory LocalStore.forTest({
    required SharedPreferences prefs,
    required Directory evidenceDir,
    Future<bool> Function(String key, String value)? persistOverride,
  }) {
    final store = LocalStore._();
    store._prefsOverride = prefs;
    store._evidenceDirOverride = evidenceDir;
    store._persistOverride = persistOverride;
    return store;
  }

  static const _pendingKey = 'fixly_pending_reports_v1';
  static const _heldKey = 'fixly_held_dashcam_drafts_v1';
  final _uuid = const Uuid();

  SharedPreferences? _prefsOverride;
  Future<bool> Function(String key, String value)? _persistOverride;
  Directory? _evidenceDirOverride;
  late SharedPreferences _prefs;
  Directory? _evidenceDir;
  List<PendingReport> _pending = [];
  List<PendingReport> _held = [];

  /// Queued-report count for UI banners; updates on enqueue/flush.
  final ValueNotifier<int> pendingCount = ValueNotifier<int>(0);

  List<PendingReport> get pendingReports => List.unmodifiable(_pending);

  /// Held dashcam drafts (T-26): separate store, never auto-flushed
  /// on reconnect/resume/start. Only an explicit citizen send
  /// releases them into the outbox.
  final ValueNotifier<int> heldCount = ValueNotifier<int>(0);
  List<PendingReport> get heldReports => List.unmodifiable(_held);

  Future<void> initialize() async {
    _prefs = _prefsOverride ?? await SharedPreferences.getInstance();
    final raw = _prefs.getString(_pendingKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw) as List<dynamic>;
        _pending = list
            .map(
              (e) =>
                  PendingReport.fromJson(Map<String, dynamic>.from(e as Map)),
            )
            .toList();
      } catch (_) {
        _pending = [];
      }
    }
    pendingCount.value = _pending.length;
    final heldRaw = _prefs.getString(_heldKey);
    if (heldRaw != null && heldRaw.isNotEmpty) {
      try {
        final list = jsonDecode(heldRaw) as List<dynamic>;
        _held = list
            .map(
              (e) =>
                  PendingReport.fromJson(Map<String, dynamic>.from(e as Map)),
            )
            .toList();
      } catch (_) {
        _held = [];
      }
    }
    // T-26 restart recovery, idempotent by id:
    // - legacy dashcam pending items without proven review are
    //   quarantined into the held store, never deleted and never
    //   auto-flushed;
    // - held drafts whose reviewed transition was persisted but
    //   whose enqueue/removal was interrupted move into the
    //   outbox (explicit send already given);
    // - an id present in both stores keeps the outbox copy.
    var recovered = false;
    final heldIds = _held.map((r) => r.id).toSet();
    final quarantine = _pending
        .where((r) => r.source == 'dashcam' && !r.reviewed)
        .toList();
    if (quarantine.isNotEmpty) {
      recovered = true;
      _pending = _pending
          .where((r) => !(r.source == 'dashcam' && !r.reviewed))
          .toList();
      _held = [
        ..._held,
        for (final r in quarantine)
          if (!heldIds.contains(r.id)) r,
      ];
    }
    final pendingIds = _pending.map((r) => r.id).toSet();
    final approved = _held.where((r) => r.reviewed).toList();
    if (approved.isNotEmpty) {
      recovered = true;
      _pending = [
        ..._pending,
        for (final r in approved)
          if (!pendingIds.contains(r.id)) r,
      ];
      _held = _held.where((r) => !r.reviewed).toList();
    }
    final outboxIds = _pending.map((r) => r.id).toSet();
    if (_held.any((r) => outboxIds.contains(r.id))) {
      recovered = true;
      _held = _held.where((r) => !outboxIds.contains(r.id)).toList();
    }
    pendingCount.value = _pending.length;
    heldCount.value = _held.length;
    if (recovered) {
      // Best effort: in-memory state is already safe (quarantined
      // drafts cannot flush), a failed write retries next start.
      await _persist();
      await _persistHeld();
    }
    // Pre-create the evidence folder in the background, as before.
    _resolveEvidenceDir().ignore();
  }

  Future<Directory> _resolveEvidenceDir() async {
    final cached = _evidenceDir;
    if (cached != null) return cached;
    final override = _evidenceDirOverride;
    final dir =
        override ??
        Directory(
          p.join(
            (await getApplicationDocumentsDirectory()).path,
            'fixly_evidence',
          ),
        );
    await dir.create(recursive: true);
    return _evidenceDir = dir;
  }

  Future<bool> _write(String key, List<PendingReport> reports) {
    final value = jsonEncode(reports.map((r) => r.toJson()).toList());
    final override = _persistOverride;
    return override != null
        ? override(key, value)
        : _prefs.setString(key, value);
  }

  /// Persists the outbox; returns the platform write result so
  /// callers can roll back instead of claiming a durable write.
  Future<bool> _persist() async {
    pendingCount.value = _pending.length;
    return _write(_pendingKey, _pending);
  }

  /// Copies a captured/picked evidence file into the app documents
  /// folder so it survives cache cleanup, returning the kept path.
  Future<String> retainEvidence(String imagePath, String id) async {
    final folder = await _resolveEvidenceDir();
    final ext = p.extension(imagePath).isEmpty
        ? '.jpg'
        : p.extension(imagePath);
    final destination = p.join(folder.path, '$id$ext');
    if (p.equals(imagePath, destination)) return destination;
    final file = await File(imagePath).copy(destination);
    return file.path;
  }

  /// SHA-256 of an evidence file, for the report's `photoHash`.
  /// Null when the file cannot be read.
  Future<String?> hashEvidence(String imagePath) async {
    try {
      final bytes = await File(imagePath).readAsBytes();
      return sha256.convert(bytes).toString();
    } catch (_) {
      return null;
    }
  }

  /// Queues a report for later submission and returns it. Pass the
  /// already-retained [evidencePath] when there is one.
  Future<PendingReport> enqueue({
    String? id,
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
    String? evidencePath,
  }) async {
    // Idempotent enqueue: the same id queued twice (double tap,
    // restart mid-submit) keeps the first copy, never duplicates.
    if (id != null) {
      for (final existing in _pending) {
        if (existing.id == id) return existing;
      }
      // T-26: an unreviewed held draft can never slip into the
      // outbox through a direct enqueue; explicit release only.
      for (final existing in _held) {
        if (existing.id == id && !existing.reviewed) {
          throw StateError(
            'Held dashcam draft $id is unreviewed; explicit send required.',
          );
        }
      }
    }
    final report = PendingReport(
      id: id ?? _uuid.v4(),
      citizenId: citizenId,
      citizenName: citizenName,
      category: category,
      locality: locality,
      description: description,
      source: source,
      createdAt: DateTime.now(),
      latitude: latitude,
      longitude: longitude,
      gpsAccuracyM: gpsAccuracyM,
      gpsCapturedAt: gpsCapturedAt,
      gpsMocked: gpsMocked,
      localityVerified: localityVerified,
      localitySource: localitySource,
      gpsFlags: gpsFlags,
      photoHash: photoHash,
      evidencePath: evidencePath,
      // A direct enqueue is an explicit citizen send.
      reviewed: true,
    );
    final before = _pending;
    _pending = [..._pending, report];
    if (!await _persist()) {
      _pending = before;
      pendingCount.value = _pending.length;
      throw StateError('Could not persist queued report ${report.id}.');
    }
    return report;
  }

  Future<void> removePending(String id) async {
    final before = _pending;
    _pending = _pending.where((r) => r.id != id).toList();
    if (!await _persist()) {
      _pending = before;
      pendingCount.value = _pending.length;
      throw StateError('Could not persist outbox removal of $id.');
    }
  }

  Future<bool> _persistHeld() async {
    heldCount.value = _held.length;
    return _write(_heldKey, _held);
  }

  /// Holds a dashcam capture as a draft. Same fields as [enqueue]
  /// but stored separately and excluded from [flushPending].
  Future<PendingReport> enqueueHeld({
    String? id,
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
    String? evidencePath,
  }) async {
    if (id != null) {
      for (final existing in [..._held, ..._pending]) {
        if (existing.id == id) return existing;
      }
    }
    final report = PendingReport(
      id: id ?? _uuid.v4(),
      citizenId: citizenId,
      citizenName: citizenName,
      category: category,
      locality: locality,
      description: description,
      source: source,
      createdAt: DateTime.now(),
      latitude: latitude,
      longitude: longitude,
      gpsAccuracyM: gpsAccuracyM,
      gpsCapturedAt: gpsCapturedAt,
      gpsMocked: gpsMocked,
      localityVerified: localityVerified,
      localitySource: localitySource,
      gpsFlags: gpsFlags,
      photoHash: photoHash,
      evidencePath: evidencePath,
    );
    final before = _held;
    _held = [..._held, report];
    if (!await _persistHeld()) {
      _held = before;
      heldCount.value = _held.length;
      throw StateError('Could not persist held draft ${report.id}.');
    }
    return report;
  }

  Future<void> removeHeld(String id) async {
    final before = _held;
    _held = _held.where((r) => r.id != id).toList();
    if (!await _persistHeld()) {
      _held = before;
      heldCount.value = _held.length;
      throw StateError('Could not persist held-draft removal of $id.');
    }
  }

  /// Explicit citizen send (T-26), the only path out of the held
  /// store, same UUID and owner throughout:
  /// 1. the reviewed/approved transition is persisted in the
  ///    held store BEFORE any enqueue (failure: rollback, draft
  ///    stays held and unreviewed, nothing flushes);
  /// 2. the durable outbox enqueue is awaited and checked
  ///    (failure: rollback outbox, reviewed draft stays held and
  ///    restart recovery completes the enqueue idempotently);
  /// 3. only then is the draft removed from the held store
  ///    (failure: duplicate in both stores, deduped by id on
  ///    restart/release, create-if-absent prevents duplicates).
  Future<int> releaseHeldAndFlush(
    ReportService reportService, {
    required String citizenId,
    Set<String>? onlyIds,
  }) async {
    // onlyIds: release exactly the reviewed held drafts (dashcam
    // summary Send); other held drafts stay held, never released
    // unseen. Null releases all of the citizen's (My Reports).
    bool selected(PendingReport r) =>
        r.citizenId == citizenId &&
        (onlyIds == null || onlyIds.contains(r.id));
    final mine = _held.where(selected).toList();
    if (mine.isEmpty) {
      // Reviewed captures may already be queued (released on an
      // earlier Send that could not flush): retry exactly those.
      if (onlyIds == null) return 0;
      return flushPending(
        reportService,
        citizenId: citizenId,
        force: true,
        onlyIds: onlyIds,
      );
    }
    final heldBefore = _held;
    final approved = [for (final r in mine) r.copyWith(reviewed: true)];
    _held = [
      for (final r in _held)
        if (selected(r)) r.copyWith(reviewed: true) else r,
    ];
    if (!await _persistHeld()) {
      _held = heldBefore;
      heldCount.value = _held.length;
      throw StateError('Could not persist reviewed held drafts.');
    }
    final pendingBefore = _pending;
    final pendingIds = _pending.map((r) => r.id).toSet();
    _pending = [
      ..._pending,
      for (final r in approved)
        if (!pendingIds.contains(r.id)) r,
    ];
    if (!await _persist()) {
      _pending = pendingBefore;
      pendingCount.value = _pending.length;
      throw StateError('Could not persist outbox enqueue of held drafts.');
    }
    _held = _held.where((r) => !selected(r)).toList();
    if (!await _persistHeld()) {
      // Draft is durably in the outbox; keep the held copy in
      // memory too so state matches disk. Restart dedupes by id.
      _held = heldBefore
          .map((r) => selected(r) ? r.copyWith(reviewed: true) : r)
          .toList();
      heldCount.value = _held.length;
      throw StateError('Could not persist held-draft removal.');
    }
    return flushPending(
      reportService,
      citizenId: citizenId,
      force: true,
      onlyIds: onlyIds,
    );
  }

  bool _flushing = false;

  /// Tries to submit queued reports for [citizenId] (other accounts'
  /// reports stay queued for their next sign-in). Returns how many
  /// were submitted.
  ///
  /// Idempotent: the queued id is the Firestore document id and the
  /// service creates-if-absent in a transaction, so a retry after a
  /// lost acknowledgement succeeds without duplicating or resetting
  /// the report; an id collision is terminal.
  /// Failures record the attempt, schedule [outboxBackoff], and turn
  /// terminal ([PendingState.failed]) after [outboxMaxAttempts] or on
  /// a permission error; terminal reports are skipped unless [force]
  /// (manual retry, which also ignores backoff). Concurrent flushes
  /// collapse into one. State is persisted after every report, so a
  /// restart mid-flush recovers attempts/backoff/terminal state.
  Future<int> flushPending(
    ReportService reportService, {
    required String citizenId,
    bool force = false,
    bool ignoreBackoff = false,
    DateTime? now,
    Set<String>? onlyIds,
  }) async {
    if (_flushing) return 0;
    _flushing = true;
    var submitted = 0;
    try {
      final at = now ?? DateTime.now();
      for (final report in [..._pending]) {
        if (report.citizenId != citizenId) continue;
        if (onlyIds != null && !onlyIds.contains(report.id)) continue;
        // T-26 defense in depth: an unreviewed dashcam item must
        // never auto-flush on any path (reconnect/resume/start/
        // force), even if quarantine was bypassed.
        if (report.source == 'dashcam' && !report.reviewed) continue;
        if (!force && report.isTerminal) continue;
        // A genuine reconnect/resume passes ignoreBackoff: the
        // network state just changed, so a backoff scheduled while
        // offline must not keep an online citizen waiting. Terminal
        // reports still need force (manual retry).
        if (!force &&
            !ignoreBackoff &&
            report.nextRetryAt != null &&
            report.nextRetryAt!.isAfter(at)) {
          continue;
        }
        try {
          await reportService.createReport(
            reportId: report.id,
            citizenId: report.citizenId,
            citizenName: report.citizenName,
            category: report.category,
            locality: report.locality,
            description: report.description,
            source: report.source,
            latitude: report.latitude,
            longitude: report.longitude,
            gpsAccuracyM: report.gpsAccuracyM,
            gpsCapturedAt: report.gpsCapturedAt,
            gpsMocked: report.gpsMocked,
            localityVerified: report.localityVerified,
            localitySource: report.localitySource,
            gpsFlags: report.gpsFlags,
            photoHash: report.photoHash,
          );
          _pending = _pending.where((r) => r.id != report.id).toList();
          submitted++;
        } catch (e) {
          final attempts = report.attempts + 1;
          final message = e.toString();
          // Only a network failure is worth automatic retries;
          // permission/rules/validation failures fail identically
          // every flush, so they go terminal immediately instead of
          // burning the retry budget while claiming to be offline.
          final nonRetryable = e is ReportException && !e.queueableOffline;
          final terminal = nonRetryable || attempts >= outboxMaxAttempts;
          _pending = [
            for (final r in _pending)
              if (r.id == report.id)
                r.copyWith(
                  attempts: attempts,
                  state: terminal ? PendingState.failed : PendingState.pending,
                  nextRetryAt: at.add(outboxBackoff(attempts)),
                  lastError: message,
                )
              else
                r,
          ];
        }
        await _persist();
      }
    } finally {
      _flushing = false;
    }
    return submitted;
  }
}
