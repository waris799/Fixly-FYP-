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
  }) {
    final store = LocalStore._();
    store._prefsOverride = prefs;
    store._evidenceDirOverride = evidenceDir;
    return store;
  }

  static const _pendingKey = 'fixly_pending_reports_v1';
  final _uuid = const Uuid();

  SharedPreferences? _prefsOverride;
  Directory? _evidenceDirOverride;
  late SharedPreferences _prefs;
  Directory? _evidenceDir;
  List<PendingReport> _pending = [];

  /// Queued-report count for UI banners; updates on enqueue/flush.
  final ValueNotifier<int> pendingCount = ValueNotifier<int>(0);

  List<PendingReport> get pendingReports => List.unmodifiable(_pending);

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

  Future<void> _persist() async {
    pendingCount.value = _pending.length;
    await _prefs.setString(
      _pendingKey,
      jsonEncode(_pending.map((r) => r.toJson()).toList()),
    );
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
    final report = PendingReport(
      id: _uuid.v4(),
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
    _pending = [..._pending, report];
    await _persist();
    return report;
  }

  Future<void> removePending(String id) async {
    _pending = _pending.where((r) => r.id != id).toList();
    await _persist();
  }

  /// Tries to submit every queued report for [citizenId] (other
  /// accounts' queued reports stay queued for their next sign-in).
  /// Returns how many were submitted. Failures stay queued; one
  /// failure does not block the rest.
  Future<int> flushPending(
    ReportService reportService, {
    required String citizenId,
  }) async {
    var submitted = 0;
    for (final report in [..._pending]) {
      if (report.citizenId != citizenId) continue;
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
      } catch (_) {
        // Still offline / rejected: keep it queued for next time.
      }
    }
    if (submitted > 0) await _persist();
    return submitted;
  }
}
