import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fixly/core/theme.dart';
import 'package:fixly/features/camera/photo_report.dart';
import 'package:fixly/features/citizen/citizen_shell.dart';
import 'package:fixly/models/report.dart';
import 'package:fixly/services/auth_service.dart';
import 'package:fixly/services/connectivity_service.dart';
import 'package:fixly/services/local_store.dart';
import 'package:fixly/services/location_service.dart';
import 'package:fixly/services/report_service.dart';

const citizen = AuthUserProfile(
  uid: 'citizen-1',
  name: 'Mahad Akbar',
  email: 'a@b.com',
  role: UserRole.citizen,
);

class FakeReports implements ReportService {
  ReportException? createError;
  final List<String?> createdIds = [];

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
    if (createError != null) throw createError!;
    createdIds.add(reportId);
    return reportId ?? 'created-1';
  }

  @override
  Stream<List<Report>> watchMyReports(String uid) => Stream.value(const []);

  @override
  Stream<List<Report>> watchEmployeeTasks(String uid) => Stream.value(const []);

  @override
  Future<void> updateStatus({
    required String id,
    required ReportStatus status,
    required String by,
    required String byUid,
    String? note,
  }) async {}
}

class FakeLocation implements LocationService {
  @override
  Future<GeoFix?> currentFix() async => null;

  @override
  Stream<GeoFix> watchFixes() => const Stream.empty();

  @override
  Future<String?> reverseLocality(double latitude, double longitude) async =>
      null;

  @override
  Future<String?> reverseAddress(double latitude, double longitude) async =>
      null;
}

class FakeConnectivity implements ConnectivityService {
  final controller = StreamController<bool>.broadcast();

  @override
  Stream<bool> get onlineChanges => controller.stream;

  @override
  Future<bool> isOnline() async => true;
}

Widget wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildFixlyTheme(),
  home: Scaffold(body: child),
);

Future<LocalStore> testStore(Directory dir) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final store = LocalStore.forTest(prefs: prefs, evidenceDir: dir);
  await store.initialize();
  return store;
}

Future<void> submitReview(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.tap(find.text('Pothole'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).first, 'Johar Town, Lahore');
  await tester.scrollUntilVisible(
    find.text('Send report'),
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.tap(find.text('Send report'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(412, 915);
    view.devicePixelRatio = 1.0;
  });

  test('only network failures are queueable offline', () {
    expect(reportErrorKindForCode('unavailable'), ReportErrorKind.network);
    expect(
      reportErrorKindForCode('deadline-exceeded'),
      ReportErrorKind.network,
    );
    expect(
      reportErrorKindForCode('permission-denied'),
      ReportErrorKind.permission,
    );
    expect(
      reportErrorKindForCode('unauthenticated'),
      ReportErrorKind.permission,
    );
    expect(reportErrorKindForCode('invalid-argument'), ReportErrorKind.other);
    expect(
      const ReportException(
        'x',
        kind: ReportErrorKind.network,
      ).queueableOffline,
      isTrue,
    );
    expect(
      const ReportException(
        'x',
        kind: ReportErrorKind.permission,
      ).queueableOffline,
      isFalse,
    );
    expect(const ReportException('x').queueableOffline, isFalse);
  });

  test('isOnlineResults treats none/empty as offline', () {
    expect(isOnlineResults(const []), isFalse);
    expect(isOnlineResults(const [ConnectivityResult.none]), isFalse);
    expect(isOnlineResults(const [ConnectivityResult.wifi]), isTrue);
    expect(
      isOnlineResults(const [
        ConnectivityResult.none,
        ConnectivityResult.mobile,
      ]),
      isTrue,
    );
  });

  testWidgets('online permission failure is shown, not queued as offline', (
    tester,
  ) async {
    late Directory dir;
    late LocalStore store;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('fixly_laneA_');
      store = await testStore(Directory('${dir.path}/evidence'));
    });
    addTearDown(() => dir.delete(recursive: true));
    final reports = FakeReports()
      ..createError = const ReportException(
        'Your account does not have permission to do that. '
        'Contact support or your department administrator.',
        kind: ReportErrorKind.permission,
        code: 'permission-denied',
      );
    await tester.pumpWidget(
      wrap(
        PhotoAiReviewScreen(
          reportService: reports,
          profile: citizen,
          locationService: FakeLocation(),
          localStore: store,
        ),
      ),
    );
    await submitReview(tester);
    expect(find.byType(PhotoAiReviewScreen), findsOneWidget);
    expect(find.text('Could not send report'), findsOneWidget);
    expect(find.textContaining('does not have permission'), findsOneWidget);
    expect(find.text('Report queued'), findsNothing);
    expect(find.textContaining('reconnect'), findsNothing);
    expect(store.pendingCount.value, 0);
  });

  testWidgets('reconnect auto-flushes the queued report', (tester) async {
    late Directory dir;
    late LocalStore store;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('fixly_laneA_');
      store = await testStore(Directory('${dir.path}/evidence'));
      await store.enqueue(
        id: 'queued-1',
        citizenId: 'citizen-1',
        citizenName: 'Mahad Akbar',
        category: 'Pothole',
        locality: 'Johar Town, Lahore',
        description: '',
        source: 'photo',
      );
    });
    addTearDown(() => dir.delete(recursive: true));
    // Still offline at shell start: initial flush fails, backoff set.
    final reports = FakeReports()
      ..createError = const ReportException(
        'Network error.',
        kind: ReportErrorKind.network,
        code: 'unavailable',
      );
    final connectivity = FakeConnectivity();
    addTearDown(connectivity.controller.close);
    await tester.pumpWidget(
      wrap(
        CitizenShell(
          profile: citizen,
          reportService: reports,
          localStore: store,
          connectivityService: connectivity,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(store.pendingCount.value, 1);
    expect(store.pendingReports.single.attempts, greaterThanOrEqualTo(1));

    // Back online inside the backoff window: auto-send, no restart.
    reports.createError = null;
    connectivity.controller.add(false);
    connectivity.controller.add(true);
    await tester.pumpAndSettle();
    expect(reports.createdIds, ['queued-1']);
    expect(store.pendingCount.value, 0);
  });
}
