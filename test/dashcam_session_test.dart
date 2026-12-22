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
  });
}
