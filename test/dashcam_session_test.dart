import 'dart:async';
import 'dart:io';

import 'package:fixly/core/theme.dart';
import 'package:fixly/features/camera/camera_page.dart';
import 'package:fixly/features/dashcam/dashcam_screens.dart';
import 'package:fixly/features/dashcam/dashcam_session.dart';
import 'package:fixly/models/report.dart';
import 'package:fixly/services/auth_service.dart';
import 'package:fixly/services/local_store.dart';
import 'package:fixly/services/report_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

DashcamCaptureRecord capture({
  String id = 'capture-1',
  String category = 'Pothole',
  DateTime? at,
  double? latitude = 31.4800,
  double? longitude = 74.3200,
}) => DashcamCaptureRecord(
  id: id,
  category: category,
  label: category.toLowerCase(),
  confidence: 0.87,
  capturedAt: at ?? DateTime(2026, 12, 22, 10),
  latitude: latitude,
  longitude: longitude,
  gpsAccuracyM: 8,
  locality: 'Johar Town, Lahore',
);

class _FakeReports implements ReportService {
  final created = <Map<String, Object?>>[];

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
    created.add({'reportId': reportId, 'source': source, 'category': category});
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

class _FailingReports extends _FakeReports {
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
  }) async => throw StateError('offline');
}

const profile = AuthUserProfile(
  uid: 'citizen-1',
  name: 'Citizen One',
  email: 'citizen@example.com',
  role: UserRole.citizen,
);

Future<LocalStore> makeStore() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final dir = await Directory.systemTemp.createTemp('fixly-dashcam-test');
  final store = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
  await store.initialize();
  return store;
}

Widget wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildFixlyTheme(),
  home: Scaffold(body: child),
);

void main() {
  group('DashcamCaptureGate', () {
    final t0 = DateTime(2026, 12, 22, 10);

    test('first capture accepted, burst suppressed by cooldown', () {
      final gate = DashcamCaptureGate();
      expect(
        gate.check(
          category: 'Pothole',
          now: t0,
          latitude: 31.48,
          longitude: 74.32,
        ),
        DashcamGateDecision.accepted,
      );
      gate.record(capture(at: t0));
      // Same frame burst, any category: min gap.
      expect(
        gate.check(
          category: 'Garbage',
          now: t0.add(const Duration(seconds: 2)),
          latitude: 31.481,
          longitude: 74.321,
        ),
        DashcamGateDecision.cooldown,
      );
      // Same category still passing through frame at 10 s, far away.
      expect(
        gate.check(
          category: 'Pothole',
          now: t0.add(const Duration(seconds: 10)),
          latitude: 31.50,
          longitude: 74.34,
        ),
        DashcamGateDecision.cooldown,
      );
      // Different category after the min gap is fine.
      expect(
        gate.check(
          category: 'Garbage',
          now: t0.add(const Duration(seconds: 10)),
          latitude: 31.50,
          longitude: 74.34,
        ),
        DashcamGateDecision.accepted,
      );
    });

    test('same category nearby after cooldown is a duplicate', () {
      final gate = DashcamCaptureGate();
      gate.record(capture(at: t0));
      // ~11 m away, 60 s later (stopped in traffic by the same hole).
      expect(
        gate.check(
          category: 'Pothole',
          now: t0.add(const Duration(seconds: 60)),
          latitude: 31.4801,
          longitude: 74.3200,
        ),
        DashcamGateDecision.duplicateNearby,
      );
      // ~1.1 km away, 60 s later: a different pothole.
      expect(
        gate.check(
          category: 'Pothole',
          now: t0.add(const Duration(seconds: 60)),
          latitude: 31.4900,
          longitude: 74.3200,
        ),
        DashcamGateDecision.accepted,
      );
      // Nearby again after the dedup window: may capture again.
      expect(
        gate.check(
          category: 'Pothole',
          now: t0.add(const Duration(minutes: 11)),
          latitude: 31.4801,
          longitude: 74.3200,
        ),
        DashcamGateDecision.accepted,
      );
    });

    test('no GPS: time cooldowns still apply, capture not dropped', () {
      final gate = DashcamCaptureGate();
      gate.record(capture(at: t0, latitude: null, longitude: null));
      expect(
        gate.check(
          category: 'Pothole',
          now: t0.add(const Duration(seconds: 60)),
        ),
        DashcamGateDecision.accepted,
      );
    });

    test('stack cap and discard frees dedup footprint', () {
      final gate = DashcamCaptureGate(maxCaptures: 1);
      gate.record(capture(at: t0));
      expect(
        gate.check(
          category: 'Garbage',
          now: t0.add(const Duration(minutes: 1)),
          latitude: 31.6,
          longitude: 74.4,
        ),
        DashcamGateDecision.stackFull,
      );
      gate.forget('capture-1');
      expect(gate.count, 0);
      expect(
        gate.check(
          category: 'Pothole',
          now: t0.add(const Duration(seconds: 1)),
        ),
        DashcamGateDecision.accepted,
      );
    });

    test('stop settles in-flight capture into summary stack', () async {
      final gate = DashcamCaptureGate();
      // Capture still holding/recording when Stop is pressed.
      final inFlight = Future<void>.delayed(
        const Duration(milliseconds: 50),
        () => gate.record(capture(id: 'late-1')),
      );
      await settleInFlightCapture(inFlight);
      expect(gate.accepted.map((r) => r.id), ['late-1']);
      // Null, erroring and over-long captures never block Stop.
      await settleInFlightCapture(null);
      await settleInFlightCapture(Future<void>.error(StateError('x')));
      await settleInFlightCapture(
        Future<void>.delayed(const Duration(seconds: 5)),
        timeout: const Duration(milliseconds: 10),
      );
    });

    test('settle bound covers inference + geocode + evidence write', () {
      // Inference timeout 5 s + reverse-geocode timeout 3 s +
      // evidence write/hash/enqueueHeld must fit, or the stop
      // summary can miss a capture that is still holding.
      expect(
        dashcamSettleTimeout,
        greaterThanOrEqualTo(const Duration(seconds: 12)),
      );
    });

    test('capture finishing after dispose still records held draft', () async {
      // Simulates back-navigation mid-inference: no mounted
      // widget remains, but the in-flight capture future must
      // still complete its hold + gate record.
      final gate = DashcamCaptureGate();
      var disposed = false;
      final inFlight = Future<void>.delayed(
        const Duration(milliseconds: 30),
        () {
          // No mounted check here: recording is not UI work.
          gate.record(capture(id: 'after-dispose'));
        },
      );
      disposed = true;
      await settleInFlightCapture(inFlight);
      expect(disposed, isTrue);
      expect(gate.accepted.map((r) => r.id), ['after-dispose']);
    });

    test('settle outcome distinguishes pending from settled', () async {
      expect(
        await settleInFlightCapture(null),
        DashcamSettleOutcome.none,
      );
      expect(
        await settleInFlightCapture(Future<void>.value()),
        DashcamSettleOutcome.settled,
      );
      expect(
        await settleInFlightCapture(Future<void>.error(StateError('x'))),
        DashcamSettleOutcome.failed,
      );
      // Over-long capture: pending, not settled — summary must not
      // claim a complete stack while the draft is still holding.
      expect(
        await settleInFlightCapture(
          Future<void>.delayed(const Duration(seconds: 5)),
          timeout: const Duration(milliseconds: 10),
        ),
        DashcamSettleOutcome.pending,
      );
    });

    test('haversine and session clock', () {
      expect(haversineMeters(31.48, 74.32, 31.48, 74.32), 0);
      expect(haversineMeters(31.48, 74.32, 31.49, 74.32), closeTo(1112, 5));
      expect(formatSessionElapsed(const Duration(seconds: 65)), '01:05');
      expect(
        formatSessionElapsed(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '1:02:03',
      );
    });
  });

  group('DashcamStartGate', () {
    test('hung start: watchdog restart queues, not dropped', () {
      final gate = DashcamStartGate();
      final hung = gate.begin()!;
      // Watchdog fires at 3 s while start hangs to the 5 s stream
      // timeout: invalidate stale controller, then request restart.
      gate.invalidate();
      expect(gate.isCurrent(hung), isFalse);
      expect(gate.begin(), isNull); // queued behind hung start
      expect(gate.restartQueued, isTrue);
      // Hung start finally finishes: caller must start again.
      expect(gate.finish(hung), isTrue);
      final retry = gate.begin()!;
      expect(gate.isCurrent(retry), isTrue);
      expect(gate.isCurrent(hung), isFalse);
      expect(gate.finish(retry), isFalse);
    });

    test('late completion after stop does not restart', () {
      final gate = DashcamStartGate();
      final start = gate.begin()!;
      gate.invalidate(); // Stop / dispose / lifecycle pause
      expect(gate.isCurrent(start), isFalse);
      expect(gate.finish(start), isFalse);
      expect(gate.inProgress, isFalse);
    });

    test('normal start stays current until replaced', () {
      final gate = DashcamStartGate();
      final first = gate.begin()!;
      expect(gate.finish(first), isFalse);
      expect(gate.isCurrent(first), isTrue); // running controller
      final second = gate.begin()!;
      expect(gate.isCurrent(first), isFalse); // stale frames ignored
      expect(gate.isCurrent(second), isTrue);
    });
  });

  group('awaitWithLateDisposal', () {
    test('value arriving after timeout is disposed, not leaked', () async {
      var disposed = false;
      await expectLater(
        awaitWithLateDisposal<String>(
          Future<String>.delayed(
            const Duration(milliseconds: 60),
            () => 'late-camera',
          ),
          timeout: const Duration(milliseconds: 10),
          onLateValue: (_) => disposed = true,
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(disposed, isFalse); // not yet arrived
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(disposed, isTrue);
    });

    test('in-time value is returned and not disposed', () async {
      var disposed = false;
      final value = await awaitWithLateDisposal<String>(
        Future<String>.value('camera'),
        timeout: const Duration(seconds: 1),
        onLateValue: (_) => disposed = true,
      );
      expect(value, 'camera');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(disposed, isFalse);
    });

    test('error after timeout is swallowed, timeout reported', () async {
      var disposed = false;
      await expectLater(
        awaitWithLateDisposal<String>(
          Future<String>.delayed(
            const Duration(milliseconds: 60),
            () => throw StateError('open failed late'),
          ),
          timeout: const Duration(milliseconds: 10),
          onLateValue: (_) => disposed = true,
        ),
        throwsA(isA<TimeoutException>()),
      );
      // Let the late error land; it must not surface unhandled.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(disposed, isFalse);
    });

    test('in-time error propagates', () async {
      await expectLater(
        awaitWithLateDisposal<String>(
          Future<String>.error(StateError('denied')),
          timeout: const Duration(seconds: 1),
          onLateValue: (_) {},
        ),
        throwsStateError,
      );
    });
  });

  testWidgets('summary shows pending capture, then lists it held', (
    tester,
  ) async {
    late LocalStore store;
    final record = capture(id: 'pending-1');
    final first = capture(id: 'first-1');
    await tester.runAsync(() async {
      store = await makeStore();
      await store.enqueueHeld(
        id: first.id,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: first.category,
        locality: 'Johar Town, Lahore',
        description: '',
        source: 'dashcam',
      );
      await store.enqueueHeld(
        id: record.id,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: record.category,
        locality: 'Johar Town, Lahore',
        description: '',
        source: 'dashcam',
      );
    });
    final pending = Future<DashcamCaptureOutcome>.delayed(
      const Duration(milliseconds: 100),
      () => DashcamCaptureOutcome.held(record),
    );
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: [first],
          pendingCapture: pending,
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pump();
    // Not falsely complete, and Send is paused so the unseen
    // draft cannot be released unreviewed.
    expect(find.textContaining('still finishing'), findsOneWidget);
    expect(find.textContaining('Waiting for finishing'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.textContaining('still finishing'), findsNothing);
    expect(find.text('2 capture(s) this session'), findsOneWidget);
    expect(find.textContaining('Held draft — not sent'), findsWidgets);
    expect(find.text('Send 2 held report(s) now'), findsOneWidget);
  });

  testWidgets('zero captures + pending never says No issues detected', (
    tester,
  ) async {
    late LocalStore store;
    await tester.runAsync(() async => store = await makeStore());
    final pending = Future<DashcamCaptureOutcome>.delayed(
      const Duration(milliseconds: 100),
      () => const DashcamCaptureOutcome.noDetection(),
    );
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: const [],
          pendingCapture: pending,
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Checking last capture…'), findsOneWidget);
    expect(find.text('No issues detected'), findsNothing);
    expect(find.textContaining('still finishing'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    // Only once pending resolves with no record is it honest.
    expect(find.text('No issues detected'), findsOneWidget);
  });

  testWidgets('pending capture failure recovers, Send re-enabled', (
    tester,
  ) async {
    late LocalStore store;
    final first = capture(id: 'held-1');
    await tester.runAsync(() async {
      store = await makeStore();
      await store.enqueueHeld(
        id: first.id,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: first.category,
        locality: 'Johar Town, Lahore',
        description: '',
        source: 'dashcam',
      );
    });
    final pending = Future<DashcamCaptureOutcome>.delayed(
      const Duration(milliseconds: 100),
      () => throw StateError('capture failed'),
    );
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: [first],
          pendingCapture: pending,
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Waiting for finishing'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    // Banner clears into an honest failure, Send is usable again,
    // and the listed held draft was not auto-sent or lost.
    expect(find.textContaining('still finishing'), findsNothing);
    expect(find.text('Last capture could not finish'), findsOneWidget);
    expect(find.text('Send 1 held report(s) now'), findsOneWidget);
    expect(store.heldReports.map((r) => r.id), ['held-1']);
  });

  testWidgets('zero captures + pending failure is not No issues', (
    tester,
  ) async {
    late LocalStore store;
    await tester.runAsync(() async => store = await makeStore());
    final pending = Future<DashcamCaptureOutcome>.delayed(
      const Duration(milliseconds: 100),
      () => throw StateError('capture failed'),
    );
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: const [],
          pendingCapture: pending,
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('No issues detected'), findsNothing);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('No issues detected'), findsNothing);
    expect(find.text('Last capture could not finish'), findsOneWidget);
  });


  group('typed capture outcomes', () {
    test('failure stages are typed and labelled honestly', () {
      const inference = DashcamCaptureOutcome.failed(
        DashcamCaptureFailureStage.inference,
        'model timeout',
      );
      const hold = DashcamCaptureOutcome.failed(
        DashcamCaptureFailureStage.hold,
        'disk full',
      );
      expect(inference.isFailure, isTrue);
      expect(inference.failureLabel, contains('Detection failed'));
      expect(hold.failureLabel, contains('Could not hold capture'));
      expect(const DashcamCaptureOutcome.noDetection().isFailure, isFalse);
      expect(const DashcamCaptureOutcome.skipped().isFailure, isFalse);
      expect(DashcamCaptureOutcome.held(capture()).record, isNotNull);
    });

    test('settle failed is immediate, not after the 12 s bound', () async {
      final watch = Stopwatch()..start();
      final outcome = await settleInFlightCapture(
        Future<DashcamCaptureOutcome>.error(StateError('boom')),
      );
      expect(outcome, DashcamSettleOutcome.failed);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('late cleanup error does not surface unhandled', () async {
      await expectLater(
        awaitWithLateDisposal<String>(
          Future<String>.delayed(
            const Duration(milliseconds: 60),
            () => 'late-camera',
          ),
          timeout: const Duration(milliseconds: 10),
          onLateValue: (_) async => throw StateError('dispose failed'),
        ),
        throwsA(isA<TimeoutException>()),
      );
      // Sync-throwing cleanup is contained too.
      await expectLater(
        awaitWithLateDisposal<String>(
          Future<String>.delayed(
            const Duration(milliseconds: 60),
            () => 'late-camera-2',
          ),
          timeout: const Duration(milliseconds: 10),
          onLateValue: (_) => throw StateError('dispose failed sync'),
        ),
        throwsA(isA<TimeoutException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
  });

  testWidgets('failures before Stop: summary never says No issues', (
    tester,
  ) async {
    late LocalStore store;
    await tester.runAsync(() async => store = await makeStore());
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: const [],
          failedCaptures: 2,
          lastFailure: 'Could not hold capture: disk full',
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No issues detected'), findsNothing);
    expect(find.text('Last capture could not finish'), findsOneWidget);
    expect(find.textContaining('2 capture attempt(s) failed'), findsOneWidget);
    expect(find.textContaining('disk full'), findsOneWidget);
  });

  testWidgets('typed hold failure after Stop recovers, Send re-enabled', (
    tester,
  ) async {
    late LocalStore store;
    final first = capture(id: 'held-typed-1');
    await tester.runAsync(() async {
      store = await makeStore();
      await store.enqueueHeld(
        id: first.id,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: first.category,
        locality: 'Johar Town, Lahore',
        description: '',
        source: 'dashcam',
      );
    });
    final pending = Future<DashcamCaptureOutcome>.delayed(
      const Duration(milliseconds: 100),
      () => const DashcamCaptureOutcome.failed(
        DashcamCaptureFailureStage.hold,
        'enqueue failed',
      ),
    );
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: [first],
          pendingCapture: pending,
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Waiting for finishing'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('Last capture could not finish'), findsOneWidget);
    expect(find.textContaining('enqueue failed'), findsOneWidget);
    expect(find.text('Send 1 held report(s) now'), findsOneWidget);
    expect(store.heldReports.map((r) => r.id), ['held-typed-1']);
  });

  testWidgets('Send releases only reviewed listed held ids', (tester) async {
    late LocalStore store;
    final listed = capture(id: 'listed-1');
    await tester.runAsync(() async {
      store = await makeStore();
      for (final id in ['listed-1', 'unseen-1']) {
        await store.enqueueHeld(
          id: id,
          citizenId: profile.uid,
          citizenName: profile.name,
          category: 'Pothole',
          locality: 'Johar Town, Lahore',
          description: '',
          source: 'dashcam',
        );
      }
    });
    final reports = _FakeReports();
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: [listed],
          reportService: reports,
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Send 1 held report(s) now'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    // Only the reviewed capture was created; the unseen held
    // draft was not released and remains held for review.
    expect(reports.created.map((r) => r['reportId']), ['listed-1']);
    expect(store.heldReports.map((r) => r.id), ['unseen-1']);
    expect(store.pendingReports, isEmpty);
  });

  testWidgets('summary lists classification, confidence, id, GPS, held', (
    tester,
  ) async {
    late LocalStore store;
    final record = capture(id: 'abcdef123456');
    await tester.runAsync(() async {
      store = await makeStore();
      await store.enqueueHeld(
        id: record.id,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: record.category,
        locality: 'Johar Town, Lahore',
        description: 'Auto-detected by dashcam: pothole at 87% confidence.',
        source: 'dashcam',
        latitude: record.latitude,
        longitude: record.longitude,
      );
    });
    final reports = _FakeReports();
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: [record],
          elapsed: const Duration(minutes: 12),
          reportService: reports,
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 capture(s) this session'), findsOneWidget);
    expect(find.text('Pothole · 87%'), findsOneWidget);
    expect(find.textContaining('#ABCDEF'), findsOneWidget);
    expect(find.textContaining('Held draft — not sent'), findsOneWidget);
    expect(find.textContaining('Johar Town, Lahore'), findsOneWidget);
    expect(find.textContaining('31.48000, 74.32000'), findsOneWidget);

    // Send: held draft releases and flushes with its stable id + dashcam source.
    await tester.runAsync(() async {
      await tester.tap(find.text('Send 1 held report(s) now'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(reports.created, hasLength(1));
    expect(reports.created.single['reportId'], 'abcdef123456');
    expect(reports.created.single['source'], 'dashcam');
    expect(find.textContaining('Sent'), findsWidgets);
    expect(store.pendingReports, isEmpty);
    expect(store.heldReports, isEmpty);
  });

  testWidgets('summary discard removes held capture before sending', (
    tester,
  ) async {
    late LocalStore store;
    final record = capture(id: 'discard-me-1');
    await tester.runAsync(() async {
      store = await makeStore();
      await store.enqueueHeld(
        id: record.id,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: record.category,
        locality: 'Johar Town, Lahore',
        description: '',
        source: 'dashcam',
      );
    });
    await tester.pumpWidget(
      wrap(
        DashcamSummaryScreen(
          captures: [record],
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Discard capture'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Discarded'), findsOneWidget);
    expect(store.pendingReports, isEmpty);
    expect(store.heldReports, isEmpty);
    expect(find.textContaining('Send'), findsNothing);
  });

  testWidgets('ready screen offers a real session only with live services', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    late LocalStore store;
    await tester.runAsync(() async => store = await makeStore());
    await tester.pumpWidget(
      wrap(
        DashcamReadyScreen(
          reportService: _FakeReports(),
          profile: profile,
          localStore: store,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Start dashcam session'), findsOneWidget);
    expect(find.textContaining('not yet available'), findsNothing);
    // Regression (iQOO black preview): ready screen must not own a
    // camera controller; the session is the sole camera owner.
    expect(find.byType(LiveCameraPreview), findsNothing);
  });

  group('stop failure label (never false No issues)', () {
    String? label({
      String? cameraError,
      bool sawAnyFrame = true,
      bool? detectionAvailable = true,
      bool unavailableAlreadyCounted = false,
      bool hasPendingCapture = false,
    }) => dashcamStopFailureLabel(
      cameraError: cameraError,
      sawAnyFrame: sawAnyFrame,
      detectionAvailable: detectionAvailable,
      unavailableAlreadyCounted: unavailableAlreadyCounted,
      hasPendingCapture: hasPendingCapture,
    );

    test('camera open / permission failure at Stop counts', () {
      expect(label(cameraError: 'denied'), contains('Camera unavailable'));
      expect(
        label(cameraError: 'Camera did not start within 10 seconds.'),
        contains('Camera unavailable'),
      );
    });

    test('no frame ever delivered at Stop counts', () {
      expect(label(sawAnyFrame: false), contains('no frames'));
    });

    test('model unavailable / never ready at Stop counts', () {
      expect(label(detectionAvailable: false), contains('model unavailable'));
      expect(label(detectionAvailable: null), contains('never became ready'));
    });

    test('genuine run, already-counted, pending do not double-count', () {
      expect(label(), isNull);
      // Inference path already counted unavailable once.
      expect(
        label(detectionAvailable: false, unavailableAlreadyCounted: true),
        isNull,
      );
      // Pending typed outcome counts itself in the summary.
      expect(label(detectionAvailable: null, hasPendingCapture: true), isNull);
      expect(
        label(detectionAvailable: false, hasPendingCapture: true),
        isNull,
      );
    });
  });

  test('real store: held draft never auto-flushes, even forced', () async {
    final store = await makeStore();
    await store.enqueueHeld(
      id: 'held-auto-1',
      citizenId: profile.uid,
      citizenName: profile.name,
      category: 'Pothole',
      locality: 'Johar Town, Lahore',
      description: '',
      source: 'dashcam',
    );
    final reports = _FakeReports();
    // Reconnect/resume/force flush paths must not release held.
    expect(
      await store.flushPending(reports, citizenId: profile.uid, force: true),
      0,
    );
    expect(reports.created, isEmpty);
    expect(store.heldReports.map((r) => r.id), ['held-auto-1']);
    expect(store.pendingReports, isEmpty);
  });

  test('real store: reviewed-only retry of already-queued capture', () async {
    final store = await makeStore();
    for (final id in ['reviewed-1', 'unseen-2']) {
      await store.enqueueHeld(
        id: id,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: 'Pothole',
        locality: 'Johar Town, Lahore',
        description: '',
        source: 'dashcam',
      );
    }
    // Another queued citizen report must not ride along either.
    await store.enqueue(
      id: 'photo-1',
      citizenId: profile.uid,
      citizenName: profile.name,
      category: 'Garbage',
      locality: 'Johar Town, Lahore',
      description: '',
      source: 'photo',
    );
    // First Send releases reviewed-1 to the outbox but flush fails.
    expect(
      await store.releaseHeldAndFlush(
        _FailingReports(),
        citizenId: profile.uid,
        onlyIds: {'reviewed-1'},
      ),
      0,
    );
    expect(store.heldReports.map((r) => r.id), ['unseen-2']);
    expect(
      store.pendingReports.map((r) => r.id),
      containsAll(['reviewed-1', 'photo-1']),
    );
    // Re-Send with no held reviewed left retries exactly that id.
    final reports = _FakeReports();
    expect(
      await store.releaseHeldAndFlush(
        reports,
        citizenId: profile.uid,
        onlyIds: {'reviewed-1'},
      ),
      1,
    );
    expect(reports.created.map((r) => r['reportId']), ['reviewed-1']);
    expect(store.heldReports.map((r) => r.id), ['unseen-2']);
    expect(store.pendingReports.map((r) => r.id), ['photo-1']);
  });

  test('black-preview watchdog and model preload are wired', () {
    final source = File(
      'lib/features/dashcam/dashcam_screens.dart',
    ).readAsStringSync();
    expect(source, contains('_armFrameWatchdog'));
    expect(source, contains('_framesSeen++'));
    expect(source, contains('Restarting camera preview'));
    expect(source, contains('ensureLoaded()'));
    // Plain AspectRatio preview like the working photo camera;
    // the FittedBox wrapper rendered black on the iQOO.
    expect(source, contains('1 / camera.value.aspectRatio'));
    expect(source, isNot(contains('FittedBox(')));
    expect(source, contains('frames received'));
    // Typed outcomes: inference/hold failures are counted and
    // shown, settle.failed is handled, Send is reviewed-only.
    expect(source, contains('DashcamCaptureOutcome.failed'));
    expect(source, contains('DashcamSettleOutcome.failed'));
    expect(source, contains('onlyIds: reviewedIds'));
    // Stop snapshot taken before cleanup awaits; builder reads
    // the snapshot so a pending failure cannot double-count.
    expect(source, contains('failedCaptures: failedSnapshot'));
    expect(source, contains('dashcamStopFailureLabel('));
    expect(source, isNot(contains('Inference failure clears boxes')));
  });
}
