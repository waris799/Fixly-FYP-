import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fixly/core/theme.dart';
import 'package:fixly/features/auth/auth_screens.dart';
import 'package:fixly/features/camera/photo_report.dart';
import 'package:fixly/features/citizen/citizen_shell.dart';
import 'package:fixly/features/employee/employee_shell.dart';
import 'package:fixly/features/states/state_screens.dart';
import 'package:fixly/models/capture.dart';
import 'package:fixly/models/report.dart';
import 'package:fixly/services/auth_service.dart';
import 'package:fixly/services/local_store.dart';
import 'package:fixly/services/location_service.dart';
import 'package:fixly/services/permission_service.dart';
import 'package:fixly/services/report_service.dart';

const citizen = AuthUserProfile(
  uid: 'citizen-1',
  name: 'Mahad Akbar',
  email: 'a@b.com',
  role: UserRole.citizen,
);

class FakeAuthService implements AuthService {
  AuthUserProfile? googleProfile;
  AuthException? googleError;
  int googleCalls = 0;

  @override
  Future<AuthUserProfile> signIn({
    required String email,
    required String password,
    required UserRole requiredRole,
  }) async => AuthUserProfile(
    uid: 'uid-1',
    name: 'Test',
    email: email,
    role: requiredRole,
  );

  @override
  Future<AuthUserProfile> signUpCitizen({
    required String name,
    required String email,
    required String password,
  }) async => AuthUserProfile(
    uid: 'uid-2',
    name: name,
    email: email,
    role: UserRole.citizen,
  );

  @override
  Future<AuthUserProfile?> signInWithGoogle() async {
    googleCalls++;
    if (googleError != null) throw googleError!;
    return googleProfile;
  }

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<AuthUserProfile?> restoreSession() async => null;
}

class FakeReportService implements ReportService {
  ReportException? createError;
  final List<Map<String, Object?>> created = [];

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
    created.add({
      'citizenId': citizenId,
      'category': category,
      'locality': locality,
      'source': source,
      'latitude': latitude,
      'longitude': longitude,
      'gpsAccuracyM': gpsAccuracyM,
      'photoHash': photoHash,
      'reportId': reportId,
    });
    return reportId ?? 'createdreport123';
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

class FakeLocationService implements LocationService {
  FakeLocationService(this.fix);
  final GeoFix? fix;

  @override
  Future<GeoFix?> currentFix() async => fix;

  @override
  Stream<GeoFix> watchFixes() =>
      fix == null ? const Stream.empty() : Stream.value(fix!);

  @override
  Future<String?> reverseLocality(double latitude, double longitude) async =>
      fix?.reverseLocality;

  @override
  Future<String?> reverseAddress(double latitude, double longitude) async =>
      fix?.exactAddress ?? fix?.reverseLocality;
}

class ThrowingPermissionGateway extends FakePermissionGateway {
  @override
  Future<bool> cameraGranted() async => throw StateError('plugin');
}

class FakePermissionGateway implements PermissionGateway {
  FakePermissionGateway({
    this.camera = true,
    this.location = true,
    this.cameraAlreadyGranted = false,
    this.locationAlreadyGranted = false,
  });
  final bool camera;
  final bool location;
  final bool cameraAlreadyGranted;
  final bool locationAlreadyGranted;
  int settingsCalls = 0;
  int cameraRequests = 0;
  int locationRequests = 0;

  @override
  Future<bool> cameraGranted() async => cameraAlreadyGranted;

  @override
  Future<bool> locationGranted() async => locationAlreadyGranted;

  @override
  Future<bool> requestCamera() async {
    cameraRequests++;
    return camera;
  }

  @override
  Future<bool> requestLocation() async {
    locationRequests++;
    return location;
  }

  @override
  Future<bool> openSettings() async {
    settingsCalls++;
    return true;
  }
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

void main() {
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(412, 915);
    view.devicePixelRatio = 1.0;
  });

  group('resolveGoogleProfile', () {
    test('missing document creates a citizen profile', () {
      final r = resolveGoogleProfile(
        uid: 'u1',
        authName: 'Mahad Akbar',
        authEmail: 'a@b.com',
        data: null,
      );
      expect(r.createCitizenDoc, isTrue);
      expect(r.profile.role, UserRole.citizen);
      expect(r.profile.name, 'Mahad Akbar');
      expect(r.profile.email, 'a@b.com');
    });

    test('existing employee document routes as employee', () {
      final r = resolveGoogleProfile(
        uid: 'u2',
        authName: 'Field Emp',
        authEmail: 'emp@b.com',
        data: {'name': 'Field Emp', 'email': 'emp@b.com', 'role': 'employee'},
      );
      expect(r.createCitizenDoc, isFalse);
      expect(r.profile.role, UserRole.employee);
    });

    test('officer Google is redirected to email sign-in, admin to web', () {
      // S7: officers use the mobile department dashboard via the
      // Employee > Department officer email/password tab, never Google.
      expect(
        () => resolveGoogleProfile(
          uid: 'u3',
          authName: 'Officer',
          authEmail: 'o@b.com',
          data: {'name': 'Officer', 'email': 'o@b.com', 'role': 'officer'},
        ),
        throwsA(
          isA<AuthException>().having(
            (e) => e.message,
            'message',
            contains('Department officer'),
          ),
        ),
      );
      expect(
        () => resolveGoogleProfile(
          uid: 'u3',
          authName: 'Admin',
          authEmail: 'o@b.com',
          data: {'name': 'Admin', 'email': 'o@b.com', 'role': 'admin'},
        ),
        throwsA(
          isA<AuthException>().having(
            (e) => e.message,
            'message',
            contains('web dashboard'),
          ),
        ),
      );
    });

    test('invalid role is rejected', () {
      expect(
        () => resolveGoogleProfile(
          uid: 'u4',
          authName: null,
          authEmail: 'x@b.com',
          data: {'name': 'X', 'email': 'x@b.com', 'role': 'superuser'},
        ),
        throwsA(isA<AuthException>()),
      );
    });
  });

  group('report document GPS fields', () {
    test('buildReportDocument stores coords and photo hash', () {
      final doc = buildReportDocument(
        citizenId: 'citizen-1',
        citizenName: 'Mahad Akbar',
        category: 'Pothole',
        locality: 'Model Town, Lahore',
        description: '',
        source: 'photo',
        now: DateTime(2026, 12, 18, 10),
        latitude: 31.5204,
        longitude: 74.3587,
        gpsAccuracyM: 12,
        photoHash: 'abc123',
      );
      expect(doc['latitude'], 31.5204);
      expect(doc['longitude'], 74.3587);
      expect(doc['gpsAccuracyM'], 12);
      expect(doc['photoHash'], 'abc123');
      expect(doc['photoUrl'], isNull);
    });

    test('reportFromDoc reads coords back', () {
      final report = reportFromDoc('id123456789', {
        'category': 'Pothole',
        'locality': 'Model Town, Lahore',
        'latitude': 31.5204,
        'longitude': 74.3587,
        'gpsAccuracyM': 12.4,
        'photoHash': 'abc123',
      });
      expect(report.hasCoordinates, isTrue);
      expect(report.coordinatesLabel, contains('31.5204, 74.3587'));
      expect(report.photoHash, 'abc123');
    });
  });

  testWidgets('Google button signs citizen in and routes home', (tester) async {
    final fake = FakeAuthService()..googleProfile = citizen;
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    expect(find.text('Continue with Google'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Continue with Google'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();
    expect(fake.googleCalls, 1);
    expect(find.byType(CitizenShell), findsOneWidget);
  });

  testWidgets('Google sign-in routes employee doc to employee shell', (
    tester,
  ) async {
    final fake = FakeAuthService()
      ..googleProfile = const AuthUserProfile(
        uid: 'employee-1',
        name: 'Field Emp',
        email: 'emp@b.com',
        role: UserRole.employee,
      );
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    await tester.scrollUntilVisible(
      find.text('Continue with Google'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();
    expect(find.byType(EmployeeShell), findsOneWidget);
  });

  testWidgets('cancelled Google sign-in stays without error', (tester) async {
    final fake = FakeAuthService(); // googleProfile null = cancelled
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    await tester.scrollUntilVisible(
      find.text('Continue with Google'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();
    expect(find.byType(SignInScreen), findsOneWidget);
    expect(find.text('Could not sign in'), findsNothing);
  });

  testWidgets('employee tab has no Google button', (tester) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    await tester.tap(find.text('Employee'));
    await tester.pumpAndSettle();
    expect(find.text('Continue with Google'), findsNothing);
  });

  testWidgets('photo review submits GPS coords and evidence hash', (
    tester,
  ) async {
    // Real file IO must run outside the fake-async test zone.
    late Directory dir;
    late File evidence;
    late LocalStore store;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('fixly_test_');
      // 1x1 transparent PNG as fake evidence.
      evidence = File('${dir.path}/capture.png')
        ..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
          ),
        );
      store = await testStore(Directory('${dir.path}/evidence'));
    });
    addTearDown(() => dir.delete(recursive: true));
    final reports = FakeReportService();
    await tester.pumpWidget(
      wrap(
        PhotoAiReviewScreen(
          reportService: reports,
          profile: citizen,
          capture: CapturedImage(
            evidence,
            CaptureSource.camera,
            category: 'Garbage',
          ),
          locationService: FakeLocationService(
            const GeoFix(latitude: 31.5204, longitude: 74.3587, accuracyM: 9),
          ),
          localStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('GPS attached'), findsOneWidget);
    expect(find.text('AI suggestion: Garbage'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Johar Town, Lahore');
    await tester.scrollUntilVisible(
      find.text('Send report'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    // Sending retains + hashes the evidence file (real IO).
    await tester.runAsync(() async {
      await tester.tap(find.text('Send report'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();
    expect(reports.created, hasLength(1));
    final created = reports.created.single;
    expect(created['category'], 'Garbage');
    expect(created['source'], 'photo');
    expect(created['latitude'], 31.5204);
    expect(created['longitude'], 74.3587);
    expect(created['gpsAccuracyM'], 9);
    expect(created['photoHash'], isA<String>());
    expect((created['photoHash']! as String).length, 64);
    expect(find.text('Report sent'), findsOneWidget);
  });

  testWidgets('failed submission queues offline, flush submits later', (
    tester,
  ) async {
    late Directory dir;
    late LocalStore store;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('fixly_test_');
      store = await testStore(Directory('${dir.path}/evidence'));
    });
    addTearDown(() => dir.delete(recursive: true));
    final reports = FakeReportService()
      ..createError = const ReportException(
        'Network error. Check your connection and try again.',
        kind: ReportErrorKind.network,
        code: 'unavailable',
      );
    await tester.pumpWidget(
      wrap(
        PhotoAiReviewScreen(
          reportService: reports,
          profile: citizen,
          locationService: FakeLocationService(null),
          localStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('GPS unavailable'), findsOneWidget);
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
    expect(find.text('Report queued'), findsOneWidget);
    expect(store.pendingCount.value, 1);
    expect(store.pendingReports.single.citizenId, 'citizen-1');

    // Back online: flush submits with the queued id, queue empties.
    reports.createError = null;
    final submitted = await tester.runAsync(
      () => store.flushPending(reports, citizenId: 'citizen-1'),
    );
    expect(submitted, 1);
    expect(store.pendingCount.value, 0);
    expect(
      reports.created.single['reportId'],
      isNotNull,
    ); // idempotent document id
  });

  test('flush only submits the signed-in citizen queue', () async {
    final dir = await Directory.systemTemp.createTemp('fixly_test_');
    addTearDown(() => dir.delete(recursive: true));
    final store = await testStore(Directory('${dir.path}/evidence'));
    await store.enqueue(
      citizenId: 'someone-else',
      citizenName: 'Other',
      category: 'Pothole',
      locality: 'Johar Town, Lahore',
      description: '',
      source: 'photo',
    );
    final reports = FakeReportService();
    final submitted = await store.flushPending(reports, citizenId: 'citizen-1');
    expect(submitted, 0);
    expect(store.pendingCount.value, 1);
    expect(reports.created, isEmpty);
  });

  testWidgets('denied camera permission reaches recovery with settings', (
    tester,
  ) async {
    final gateway = FakePermissionGateway(camera: false);
    await tester.pumpWidget(
      wrap(
        CameraPermissionScreen(
          reportService: FakeReportService(),
          profile: citizen,
          permissions: gateway,
        ),
      ),
    );
    await tester.pumpAndSettle();
    // No custom popup: official request fires automatically.
    expect(find.text('While using the app'), findsNothing);
    expect(gateway.cameraRequests, 1);
    expect(find.text('Access needed'), findsOneWidget);
    await tester.tap(find.text('Open Android settings'));
    await tester.pumpAndSettle();
    expect(gateway.settingsCalls, 1);
  });

  testWidgets('granted permissions continue dashcam setup', (tester) async {
    final gateway = FakePermissionGateway();
    await tester.pumpWidget(
      wrap(
        CameraPermissionScreen(
          reportService: FakeReportService(),
          profile: citizen,
          permissions: gateway,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('While using the app'), findsNothing);
    expect(gateway.cameraRequests, 1);
    expect(gateway.locationRequests, 1);
    expect(find.text('Dashcam preview'), findsWidgets);
  });

  testWidgets('locality textbox auto-fills from GPS reverse geocode', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        PhotoAiReviewScreen(
          reportService: FakeReportService(),
          profile: citizen,
          locationService: FakeLocationService(
            GeoFix(
              latitude: 31.48,
              longitude: 74.32,
              accuracyM: 9,
              capturedAt: DateTime.now(),
              reverseLocality: 'Model Town, Lahore',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.controller!.text, 'Model Town, Lahore');
    expect(find.textContaining('locality auto-filled'), findsOneWidget);
  });

  testWidgets('password eye button toggles visibility', (tester) async {
    await tester.pumpWidget(wrap(const SignInScreen()));
    await tester.enterText(find.byType(TextField).last, 'secret123');
    var field = tester.widget<TextField>(find.byType(TextField).last);
    expect(field.obscureText, isTrue);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pumpAndSettle();
    field = tester.widget<TextField>(find.byType(TextField).last);
    expect(field.obscureText, isFalse);
    await tester.tap(find.byTooltip('Hide password'));
    await tester.pumpAndSettle();
    field = tester.widget<TextField>(find.byType(TextField).last);
    expect(field.obscureText, isTrue);
  });

  testWidgets('permission failure reaches recovery, not spinner trap', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        CameraPermissionScreen(
          flow: PermissionFlow.photoCamera,
          reportService: FakeReportService(),
          profile: citizen,
          permissions: ThrowingPermissionGateway(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Allow Fixly'), findsNothing);
    expect(find.text('Access needed'), findsOneWidget);
  });

  testWidgets('already-granted camera permission skips every prompt', (
    tester,
  ) async {
    final gateway = FakePermissionGateway(
      cameraAlreadyGranted: true,
      locationAlreadyGranted: true,
    );
    await tester.pumpWidget(
      wrap(
        CameraPermissionScreen(
          reportService: FakeReportService(),
          profile: citizen,
          permissions: gateway,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Allow Fixly'), findsNothing);
    expect(find.text('Dashcam preview'), findsWidgets);
    expect(gateway.cameraRequests, 0);
    expect(gateway.locationRequests, 0);
  });
}
