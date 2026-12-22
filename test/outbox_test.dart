import 'dart:convert';
import 'dart:io';

import 'package:fixly/models/report.dart';
import 'package:fixly/services/local_store.dart';
import 'package:fixly/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeReports implements ReportService {
  Object? error;
  final createdIds = <String?>[];
  bool? lastLocalityVerified;
  String? lastLocalitySource;
  List<String>? lastGpsFlags;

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
    if (error != null) throw error!;
    createdIds.add(reportId);
    lastLocalityVerified = localityVerified;
    lastLocalitySource = localitySource;
    lastGpsFlags = gpsFlags;
    return reportId ?? 'generated';
  }

  @override
  Stream<List<Report>> watchMyReports(String uid) => const Stream.empty();

  @override
  Stream<List<Report>> watchEmployeeTasks(String uid) => const Stream.empty();

  @override
  Future<void> updateStatus({
    required String id,
    required ReportStatus status,
    required String by,
    required String byUid,
    String? note,
  }) async {}
}

Future<LocalStore> _store(Directory dir) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final store = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
  await store.initialize();
  return store;
}

Future<PendingReport> _enqueue(LocalStore store, {String? id}) => store.enqueue(
  id: id,
  citizenId: 'citizen-1',
  citizenName: 'Citizen One',
  category: 'Pothole',
  locality: 'Johar Town, Lahore',
  description: '',
  source: 'photo',
);

void main() {
  test('backoff grows and caps at 30 minutes', () {
    expect(outboxBackoff(0), Duration.zero);
    expect(outboxBackoff(1), const Duration(seconds: 30));
    expect(outboxBackoff(2), const Duration(minutes: 1));
    expect(outboxBackoff(3), const Duration(minutes: 2));
    expect(outboxBackoff(20), const Duration(minutes: 30));
  });

  test('history entries carry byUid', () {
    final doc = buildReportDocument(
      citizenId: 'citizen-1',
      citizenName: 'Citizen One',
      category: 'Pothole',
      locality: 'Johar Town',
      description: '',
      source: 'photo',
      now: DateTime(2026, 12, 21),
    );
    final history = doc['history'] as List<dynamic>;
    expect((history.single as Map)['byUid'], 'citizen-1');
  });

  test('enqueue with same id never duplicates', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_outbox_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    final first = await _enqueue(store, id: 'fixed-id');
    final second = await _enqueue(store, id: 'fixed-id');
    expect(second.id, first.id);
    expect(store.pendingCount.value, 1);
  });

  test(
    'failed flush records attempt, backoff blocks retry, force retries',
    () async {
      final dir = await Directory.systemTemp.createTemp('fixly_outbox_');
      addTearDown(() => dir.delete(recursive: true));
      final store = await _store(dir);
      await _enqueue(store);
      final reports = _FakeReports()
        ..error = const ReportException(
          'Network error.',
          kind: ReportErrorKind.network,
        );
      final now = DateTime(2026, 12, 21, 12);

      expect(
        await store.flushPending(reports, citizenId: 'citizen-1', now: now),
        0,
      );
      final queued = store.pendingReports.single;
      expect(queued.attempts, 1);
      expect(queued.state, PendingState.pending);
      expect(queued.nextRetryAt, now.add(const Duration(seconds: 30)));

      // Inside the backoff window: skipped even though network is back.
      reports.error = null;
      expect(
        await store.flushPending(
          reports,
          citizenId: 'citizen-1',
          now: now.add(const Duration(seconds: 10)),
        ),
        0,
      );
      // Manual retry ignores backoff and submits with the queued id.
      expect(
        await store.flushPending(reports, citizenId: 'citizen-1', force: true),
        1,
      );
      expect(store.pendingCount.value, 0);
      expect(reports.createdIds.single, queued.id);
    },
  );

  test('permission error is terminal; restart recovers state', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_outbox_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    await _enqueue(store);
    final reports = _FakeReports()
      ..error = const ReportException(
        'Your account does not have permission to do that.',
        kind: ReportErrorKind.permission,
        code: 'permission-denied',
      );
    await store.flushPending(reports, citizenId: 'citizen-1');
    expect(store.pendingReports.single.isTerminal, isTrue);

    // Automatic flush skips terminal reports.
    reports.error = null;
    expect(await store.flushPending(reports, citizenId: 'citizen-1'), 0);
    expect(store.pendingCount.value, 1);

    // Restart: a fresh store over the same prefs sees terminal state.
    final prefs = await SharedPreferences.getInstance();
    final reopened = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
    await reopened.initialize();
    expect(reopened.pendingReports.single.isTerminal, isTrue);
    expect(reopened.pendingReports.single.attempts, 1);
  });

  test('retry budget exhaustion turns terminal', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_outbox_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    await _enqueue(store);
    final reports = _FakeReports()
      ..error = const ReportException(
        'Network error.',
        kind: ReportErrorKind.network,
      );
    for (var i = 0; i < outboxMaxAttempts; i++) {
      await store.flushPending(reports, citizenId: 'citizen-1', force: true);
    }
    expect(store.pendingReports.single.attempts, outboxMaxAttempts);
    expect(store.pendingReports.single.isTerminal, isTrue);
  });

  test('terminal id-collision error stops automatic retries', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_outbox_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    await _enqueue(store, id: 'stable-id');
    final reports = _FakeReports()
      ..error = const ReportException('id exists', terminal: true);
    await store.flushPending(reports, citizenId: 'citizen-1');
    expect(store.pendingReports.single.isTerminal, isTrue);
    expect(store.pendingReports.single.attempts, 1);
  });

  _idempotentCreateTests();
}

void _idempotentCreateTests() {
  Map<String, dynamic> doc({
    String citizenId = 'citizen-1',
    String category = 'Pothole',
    String locality = 'Johar Town, Lahore',
  }) => buildReportDocument(
    citizenId: citizenId,
    citizenName: 'Citizen One',
    category: category,
    locality: locality,
    description: '',
    source: 'photo',
    now: DateTime(2026, 12, 21),
  );

  test('write-success/ack-loss/replay creates exactly one document', () async {
    final store = <String, Map<String, dynamic>>{};
    var writes = 0;
    Future<void> attempt() => runIdempotentCreate(
      readExisting: () async => store['stable-id'],
      write: () {
        writes++;
        store['stable-id'] = doc();
      },
      document: doc(),
    );
    await attempt(); // write succeeds, acknowledgement lost
    await attempt(); // queued replay with the same stable id
    expect(writes, 1);
    expect(store.length, 1);
  });

  test(
    'replay after report progressed still succeeds without writing',
    () async {
      final existing = doc()
        ..['status'] = 'assigned'
        ..['assignedEmployeeId'] = 'emp-1'
        ..['department'] = 'Sanitation'; // routing changed since first write
      var writes = 0;
      await runIdempotentCreate(
        readExisting: () async => existing,
        write: () => writes++,
        document: doc(),
      );
      expect(writes, 0);
      expect(existing['status'], 'assigned');
    },
  );

  test(
    'lost-ack replay: pre-T25 raw stored locality matches canonical doc',
    () async {
      // First write (pre-canonicalization) stored the raw queued
      // locality; the replay document canonicalizes the same input.
      final existing = doc(locality: 'Johar Town, Lahore')
        ..['locality'] = '  Johar   Town ,  Lahore ';
      var writes = 0;
      await runIdempotentCreate(
        readExisting: () async => existing,
        write: () => writes++,
        document: doc(locality: '  Johar   Town ,  Lahore '),
      );
      expect(writes, 0);
      // Street-first raw order is preserved by canonicalization, so
      // a pre-T25 street-first stored locality also replays clean.
      final streetFirst = doc(locality: 'Johar Town, Lahore')
        ..['locality'] = '12  Main   Boulevard , Johar  Town , Lahore';
      await runIdempotentCreate(
        readExisting: () async => streetFirst,
        write: () => writes++,
        document: doc(locality: '12  Main   Boulevard , Johar  Town , Lahore'),
      );
      expect(writes, 0);
    },
  );

  test(
    'old-id replay: legacy-promoted stored locality matches narrowly',
    () async {
      // First write (pre-fix) promoted ", Sahiwal" and stored
      // "Sahiwal"; the replay document canonicalizes to ''.
      // Same stable id + exact other payload: succeed, no write.
      final existing = doc(locality: 'Sahiwal');
      var writes = 0;
      await runIdempotentCreate(
        readExisting: () async => existing,
        write: () => writes++,
        document: doc(locality: ', Sahiwal'),
        rawLocality: ', Sahiwal',
      );
      expect(writes, 0);
      // A different stored area is still a terminal collision.
      final other = doc(locality: 'Model Town');
      await expectLater(
        runIdempotentCreate(
          readExisting: () async => other,
          write: () => writes++,
          document: doc(locality: ', Sahiwal'),
          rawLocality: ', Sahiwal',
        ),
        throwsA(
          isA<ReportException>().having((e) => e.terminal, 'terminal', isTrue),
        ),
      );
      expect(writes, 0);
    },
  );

  test(
    'both-empty canonical replay never false-acks a different raw',
    () async {
      // Stored old raw leading-empty locality; only the exact same
      // raw may replay. A different leading-empty raw (or blank)
      // canonicalizes to '' too but is a terminal collision.
      final existing = doc()..['locality'] = ', Sahiwal';
      var writes = 0;
      await runIdempotentCreate(
        readExisting: () async => existing,
        write: () => writes++,
        document: doc(locality: ', Sahiwal'),
        rawLocality: ', Sahiwal',
      );
      expect(writes, 0);
      for (final raw in [', Lahore', '']) {
        await expectLater(
          runIdempotentCreate(
            readExisting: () async => existing,
            write: () => writes++,
            document: doc(locality: raw),
            rawLocality: raw,
          ),
          throwsA(
            isA<ReportException>().having(
              (e) => e.terminal,
              'terminal',
              isTrue,
            ),
          ),
        );
      }
      expect(writes, 0);
      expect(existing['locality'], ', Sahiwal');
    },
  );

  test(
    'leading-empty locality with no existing doc terminally rejects',
    () async {
      var writes = 0;
      await expectLater(
        runIdempotentCreate(
          readExisting: () async => null,
          write: () => writes++,
          document: doc(locality: ', Sahiwal'),
          rawLocality: ', Sahiwal',
        ),
        throwsA(
          isA<ReportException>().having((e) => e.terminal, 'terminal', isTrue),
        ),
      );
      expect(writes, 0);
    },
  );

  test(
    'replay with genuinely different locality is terminal, no overwrite',
    () async {
      final existing = doc(locality: 'Johar Town, Lahore');
      var writes = 0;
      await expectLater(
        runIdempotentCreate(
          readExisting: () async => existing,
          write: () => writes++,
          document: doc(locality: 'Model Town, Lahore'),
        ),
        throwsA(
          isA<ReportException>().having((e) => e.terminal, 'terminal', isTrue),
        ),
      );
      expect(writes, 0);
      expect(existing['locality'], 'Johar Town, Lahore');
    },
  );

  test(
    'id collision with different owner/payload is terminal, no overwrite',
    () async {
      final existing = doc(citizenId: 'citizen-2', category: 'Garbage');
      var writes = 0;
      await expectLater(
        runIdempotentCreate(
          readExisting: () async => existing,
          write: () => writes++,
          document: doc(),
        ),
        throwsA(
          isA<ReportException>().having((e) => e.terminal, 'terminal', isTrue),
        ),
      );
      expect(writes, 0);
      expect(existing['citizenId'], 'citizen-2');
    },
  );

  test('locality fields survive failed flush and reach retry', () async {
    final dir = await Directory.systemTemp.createTemp('fixly-outbox-loc');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    final captured = DateTime.utc(2026, 12, 21, 10);
    await store.enqueue(
      id: 'loc-1',
      citizenId: 'citizen-1',
      citizenName: 'Citizen One',
      category: 'Pothole',
      locality: 'Johar Town, Lahore',
      description: '',
      source: 'photo',
      latitude: 31.47,
      longitude: 74.27,
      gpsAccuracyM: 12,
      gpsCapturedAt: captured,
      localityVerified: true,
      localitySource: 'gps-reverse-geocode',
      gpsFlags: const [],
    );
    final fake = _FakeReports()..error = Exception('offline');
    expect(await store.flushPending(fake, citizenId: 'citizen-1'), 0);
    expect(store.pendingReports.single.localityVerified, isTrue);
    expect(store.pendingReports.single.localitySource, 'gps-reverse-geocode');
    expect(store.pendingReports.single.gpsCapturedAt, captured);
    fake.error = null;
    expect(
      await store.flushPending(fake, citizenId: 'citizen-1', force: true),
      1,
    );
    expect(fake.lastLocalityVerified, isTrue);
    expect(fake.lastLocalitySource, 'gps-reverse-geocode');
    expect(fake.lastGpsFlags, isEmpty);
  });

  test(
    'held dashcam drafts never auto-flush, explicit send releases',
    () async {
      final dir = await Directory.systemTemp.createTemp('fixly_held_');
      addTearDown(() => dir.delete(recursive: true));
      final store = await _store(dir);
      await store.enqueueHeld(
        id: 'held-1',
        citizenId: 'citizen-1',
        citizenName: 'Citizen One',
        category: 'Pothole',
        locality: 'Kot Khadim Ali Shah, Street 10, Sahiwal',
        description: 'dashcam',
        source: 'dashcam',
      );
      // Duplicate id held twice keeps one draft.
      await store.enqueueHeld(
        id: 'held-1',
        citizenId: 'citizen-1',
        citizenName: 'Citizen One',
        category: 'Pothole',
        locality: 'Kot Khadim Ali Shah, Street 10, Sahiwal',
        description: 'dashcam',
        source: 'dashcam',
      );
      expect(store.heldCount.value, 1);
      expect(store.pendingCount.value, 0);
      final reports = _FakeReports();
      // Reconnect/resume auto-flush must not touch held drafts.
      expect(
        await store.flushPending(
          reports,
          citizenId: 'citizen-1',
          force: true,
          ignoreBackoff: true,
        ),
        0,
      );
      expect(reports.createdIds, isEmpty);
      expect(store.heldCount.value, 1);
      // Explicit send releases into outbox and flushes once.
      expect(
        await store.releaseHeldAndFlush(reports, citizenId: 'citizen-1'),
        1,
      );
      expect(reports.createdIds, ['held-1']);
      expect(store.heldCount.value, 0);
      expect(store.pendingCount.value, 0);
    },
  );

  test('held drafts survive restart and stay held', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_held_');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
    await store.initialize();
    await store.enqueueHeld(
      id: 'held-2',
      citizenId: 'citizen-1',
      citizenName: 'Citizen One',
      category: 'Garbage',
      locality: 'Sahiwal',
      description: '',
      source: 'dashcam',
    );
    final reopened = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
    await reopened.initialize();
    expect(reopened.heldReports.single.id, 'held-2');
    expect(reopened.pendingReports, isEmpty);
    await reopened.removeHeld('held-2');
    expect(reopened.heldCount.value, 0);
  });

  // T-26 acceptance regressions.
  Map<String, dynamic> legacyJson({
    required String id,
    required String source,
    bool? reviewed,
  }) => {
    'id': id,
    'citizenId': 'citizen-1',
    'citizenName': 'Citizen One',
    'category': 'Pothole',
    'locality': 'Sahiwal',
    'description': '',
    'source': source,
    'createdAt': DateTime(2026, 12, 22).toIso8601String(),
    if (reviewed != null) 'reviewed': reviewed,
  };

  test(
    'legacy unreviewed dashcam pending is quarantined, not flushed',
    () async {
      final dir = await Directory.systemTemp.createTemp('fixly_held_');
      addTearDown(() => dir.delete(recursive: true));
      SharedPreferences.setMockInitialValues({
        'fixly_pending_reports_v1': jsonEncode([
          legacyJson(id: 'legacy-dash', source: 'dashcam'),
          legacyJson(id: 'legacy-photo', source: 'photo'),
        ]),
      });
      final prefs = await SharedPreferences.getInstance();
      final store = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
      await store.initialize();
      expect(store.heldReports.map((r) => r.id), ['legacy-dash']);
      expect(store.pendingReports.map((r) => r.id), ['legacy-photo']);
      final reports = _FakeReports();
      await store.flushPending(reports, citizenId: 'citizen-1', force: true);
      expect(reports.createdIds, ['legacy-photo']);
      expect(store.heldCount.value, 1);
    },
  );

  test(
    'reviewed held draft recovers into outbox on restart, same id',
    () async {
      final dir = await Directory.systemTemp.createTemp('fixly_held_');
      addTearDown(() => dir.delete(recursive: true));
      SharedPreferences.setMockInitialValues({
        'fixly_held_dashcam_drafts_v1': jsonEncode([
          legacyJson(id: 'approved-1', source: 'dashcam', reviewed: true),
          legacyJson(id: 'held-3', source: 'dashcam', reviewed: false),
        ]),
      });
      final prefs = await SharedPreferences.getInstance();
      final store = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
      await store.initialize();
      expect(store.pendingReports.map((r) => r.id), ['approved-1']);
      expect(store.pendingReports.single.citizenId, 'citizen-1');
      expect(store.heldReports.map((r) => r.id), ['held-3']);
      // Idempotent: a second restart does not duplicate.
      final reopened = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
      await reopened.initialize();
      expect(reopened.pendingReports.map((r) => r.id), ['approved-1']);
      expect(reopened.heldReports.map((r) => r.id), ['held-3']);
    },
  );

  test('persistence failure on reviewed transition keeps draft held', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_held_');
    addTearDown(() => dir.delete(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var failWrites = false;
    final store = LocalStore.forTest(
      prefs: prefs,
      evidenceDir: dir,
      persistOverride: (key, value) async =>
          failWrites ? false : prefs.setString(key, value),
    );
    await store.initialize();
    await store.enqueueHeld(
      id: 'held-fail',
      citizenId: 'citizen-1',
      citizenName: 'Citizen One',
      category: 'Pothole',
      locality: 'Sahiwal',
      description: '',
      source: 'dashcam',
    );
    failWrites = true;
    final reports = _FakeReports();
    await expectLater(
      store.releaseHeldAndFlush(reports, citizenId: 'citizen-1'),
      throwsStateError,
    );
    expect(reports.createdIds, isEmpty);
    expect(store.pendingReports, isEmpty);
    expect(store.heldReports.single.reviewed, isFalse);
  });

  test('direct enqueue of unreviewed held id is refused', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_held_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    await store.enqueueHeld(
      id: 'held-guard',
      citizenId: 'citizen-1',
      citizenName: 'Citizen One',
      category: 'Pothole',
      locality: 'Sahiwal',
      description: '',
      source: 'dashcam',
    );
    await expectLater(
      store.enqueue(
        id: 'held-guard',
        citizenId: 'citizen-1',
        citizenName: 'Citizen One',
        category: 'Pothole',
        locality: 'Sahiwal',
        description: '',
        source: 'dashcam',
      ),
      throwsStateError,
    );
    expect(store.pendingReports, isEmpty);
    expect(store.heldCount.value, 1);
  });
}
