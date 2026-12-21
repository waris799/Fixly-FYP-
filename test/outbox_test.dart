import 'dart:io';

import 'package:fixly/models/report.dart';
import 'package:fixly/services/local_store.dart';
import 'package:fixly/services/report_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeReports implements ReportService {
  Object? error;
  final createdIds = <String?>[];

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
    String? photoHash,
    String? reportId,
  }) async {
    if (error != null) throw error!;
    createdIds.add(reportId);
    return reportId ?? 'generated';
  }

  @override
  Stream<List<Report>> watchMyReports(String uid) => const Stream.empty();

  @override
  Stream<List<Report>> watchEmployeeTasks(String uid) =>
      const Stream.empty();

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

Future<PendingReport> _enqueue(LocalStore store, {String? id}) =>
    store.enqueue(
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

  test('failed flush records attempt, backoff blocks retry, force retries',
      () async {
    final dir = await Directory.systemTemp.createTemp('fixly_outbox_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    await _enqueue(store);
    final reports = _FakeReports()
      ..error = const ReportException('Network error.');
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
  });

  test('permission error is terminal; restart recovers state', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_outbox_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await _store(dir);
    await _enqueue(store);
    final reports = _FakeReports()
      ..error = const ReportException(
        'Your account does not have permission to do that.',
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
      ..error = const ReportException('Network error.');
    for (var i = 0; i < outboxMaxAttempts; i++) {
      await store.flushPending(reports, citizenId: 'citizen-1', force: true);
    }
    expect(store.pendingReports.single.attempts, outboxMaxAttempts);
    expect(store.pendingReports.single.isTerminal, isTrue);
  });
}
