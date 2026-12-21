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
  }) => buildReportDocument(
    citizenId: citizenId,
    citizenName: 'Citizen One',
    category: category,
    locality: 'Johar Town, Lahore',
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
}
