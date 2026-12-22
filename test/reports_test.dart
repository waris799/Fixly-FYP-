import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fixly/models/report.dart';
import 'package:fixly/features/citizen/citizen_shell.dart';
import 'package:fixly/features/employee/employee_shell.dart';
import 'package:fixly/features/camera/photo_report.dart';
import 'package:fixly/features/states/state_screens.dart';
import 'package:fixly/services/auth_service.dart';
import 'package:fixly/services/report_service.dart';
import 'package:fixly/core/theme.dart';
import 'package:fixly/widgets/fixly_widgets.dart';

const citizen = AuthUserProfile(
  uid: 'citizen-1',
  name: 'Mahad Akbar',
  email: 'a@b.com',
  role: UserRole.citizen,
);

const employee = AuthUserProfile(
  uid: 'employee-1',
  name: 'Field Emp',
  email: 'emp@b.com',
  role: UserRole.employee,
);

/// In-memory [ReportService] fake built on the same pure document
/// builders/mappers as the real service: tests never touch Firebase.
class FakeReportService implements ReportService {
  FakeReportService([List<Report> seed = const []]) : _reports = [...seed];

  final List<Report> _reports;
  final _changes = StreamController<List<Report>>.broadcast();
  int _nextId = 1;

  ReportException? createError;
  String? lastSource;
  String? lastCategory;
  String? lastLocality;
  String? lastDescription;
  String? lastCitizenId;
  double? lastLatitude;
  double? lastLongitude;
  String? lastPhotoHash;
  String? lastReportId;

  List<Report> get reports => List.unmodifiable(_reports);

  void _emit() => _changes.add([..._reports]);

  Stream<List<Report>> _watch(bool Function(Report) matches) async* {
    yield sortReportsNewestFirst(_reports.where(matches).toList());
    yield* _changes.stream.map(
      (all) => sortReportsNewestFirst(all.where(matches).toList()),
    );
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
    if (createError != null) throw createError!;
    lastCitizenId = citizenId;
    lastCategory = category;
    lastLocality = locality;
    lastDescription = description;
    lastSource = source;
    lastLatitude = latitude;
    lastLongitude = longitude;
    lastPhotoHash = photoHash;
    lastReportId = reportId;
    final id = reportId ?? 'testreport${_nextId++}abcdef';
    _reports.add(
      reportFromDoc(
        id,
        buildReportDocument(
          citizenId: citizenId,
          citizenName: citizenName,
          category: category,
          locality: locality,
          description: description,
          source: source,
          now: DateTime(2026, 12, 17, 21, 30),
          latitude: latitude,
          longitude: longitude,
          gpsAccuracyM: gpsAccuracyM,
          photoHash: photoHash,
        ),
      ),
    );
    _emit();
    return id;
  }

  @override
  Stream<List<Report>> watchMyReports(String uid) =>
      _watch((r) => r.citizenId == uid);

  @override
  Stream<List<Report>> watchEmployeeTasks(String uid) =>
      _watch((r) => r.assignedEmployeeId == uid);

  @override
  Future<void> updateStatus({
    required String id,
    required ReportStatus status,
    required String by,
    required String byUid,
    String? note,
  }) async {
    final index = _reports.indexWhere((r) => r.id == id);
    final report = _reports[index];
    _reports[index] = report.copyWith(
      status: status,
      history: [
        ...report.history,
        ReportHistoryEntry(
          status: status,
          at: DateTime(2026, 12, 17, 22),
          by: by,
          note: note,
        ),
      ],
    );
    _emit();
  }
}

Report seedReport({
  required String id,
  String category = 'Pothole',
  ReportStatus status = ReportStatus.submitted,
  String locality = 'Model Town, Lahore',
  String? citizenId = 'citizen-1',
  String? assignedEmployeeId,
  DateTime? createdAt,
  List<ReportHistoryEntry> history = const [],
}) {
  return Report(
    id: id,
    category: category,
    capturedLabel: 'Today, 9:41 AM',
    source: 'Photo',
    status: status,
    locationLabel: locality,
    department: departmentForCategory(category),
    citizenId: citizenId,
    citizenName: 'Mahad Akbar',
    assignedEmployeeId: assignedEmployeeId,
    assignedEmployeeName: assignedEmployeeId == null ? null : 'Field Emp',
    createdAt: createdAt,
    history: history,
  );
}

Widget wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildFixlyTheme(),
  home: Scaffold(body: child),
);

void main() {
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .first;
    view.physicalSize = const Size(412, 915);
    view.devicePixelRatio = 1.0;
  });

  group('departmentForCategory', () {
    test('routes every category to its department', () {
      expect(departmentForCategory('Pothole'), 'Roads Department');
      expect(departmentForCategory('Garbage'), 'Sanitation');
      expect(departmentForCategory('Streetlight'), 'Street Lighting');
      expect(departmentForCategory('Sewage leak'), 'Water & Sewerage');
    });

    test('unknown category falls back instead of losing the report', () {
      expect(departmentForCategory('Fallen tree'), 'Municipal Services');
    });
  });

  group('locality routing rules', () {
    RoutingRule rule({
      String id = 'rule-1',
      String locality = 'Model Town',
      String category = 'Pothole',
      String department = 'Sanitation',
      String priority = 'High',
      bool active = true,
    }) => RoutingRule(
      id: id,
      locality: locality,
      category: category,
      department: department,
      priority: priority,
      active: active,
    );

    test('normalizeLocality is Firestore-exact, preserving spacing', () {
      expect(normalizeLocality('  Model   Town , Lahore'), 'model   town');
      expect(normalizeLocality('Johar Town'), 'johar town');
      expect(normalizeLocality(''), '');
      expect(normalizeLocality(', Sahiwal'), '');
    });

    test('leading-empty locality explicit-rejects, never promotes', () {
      // Area segment missing: canonical form is empty, not the
      // second segment promoted to the routing area.
      expect(canonicalLocality(', Sahiwal'), '');
      expect(canonicalLocality('  , Model Town, Lahore'), '');
      expect(canonicalLocality(',, Sahiwal'), '');
      // Later empty segments still drop; area-first form intact.
      expect(canonicalLocality('Model Town,, Lahore'), 'Model Town, Lahore');
      // Even a Sahiwal rule must not match a leading-empty report.
      expect(
        selectRoutingRule(
          [rule(locality: 'Sahiwal')],
          locality: ', Sahiwal',
          category: 'Pothole',
        ),
        isNull,
      );
      // Stored document locality is empty, so rules/create reject
      // it instead of routing by the promoted segment.
      final doc = buildReportDocument(
        citizenId: 'citizen-1',
        citizenName: 'Mahad Akbar',
        category: 'Pothole',
        locality: ', Sahiwal',
        description: '',
        source: 'photo',
        now: DateTime(2026, 12, 22),
      );
      expect(doc['locality'], '');
    });

    test('matching active rule wins over category routing', () {
      final selected = selectRoutingRule(
        [rule()],
        locality: 'Model Town, Lahore',
        category: 'Pothole',
      );
      expect(selected?.department, 'Sanitation');
      expect(selected?.priority, 'High');
    });

    test('inactive, other-category and other-locality rules do not match', () {
      expect(
        selectRoutingRule(
          [rule(active: false)],
          locality: 'Model Town',
          category: 'Pothole',
        ),
        isNull,
      );
      expect(
        selectRoutingRule(
          [rule(category: 'Garbage')],
          locality: 'Model Town',
          category: 'Pothole',
        ),
        isNull,
      );
      expect(
        selectRoutingRule(
          [rule(locality: 'Garden Town')],
          locality: 'Model Town',
          category: 'Pothole',
        ),
        isNull,
      );
    });

    test('highest priority matching rule wins', () {
      final selected = selectRoutingRule(
        [
          rule(id: 'low', priority: 'Low', department: 'Street Lighting'),
          rule(id: 'high', priority: 'High'),
        ],
        locality: 'model town',
        category: 'Pothole',
      );
      expect(selected?.id, 'high');
    });

    test('buildReportDocument stores rule routing, else category fallback', () {
      final now = DateTime(2026, 12, 20, 21, 42);
      final routed = buildReportDocument(
        citizenId: 'citizen-1',
        citizenName: 'Mahad Akbar',
        category: 'Pothole',
        locality: 'Model Town, Lahore',
        description: 'Deep pothole',
        source: 'photo',
        now: now,
        routedDepartment: 'Sanitation',
        routingRuleId: 'rule-1',
        routingPriority: 'High',
      );
      expect(routed['department'], 'Sanitation');
      expect(routed['routingRuleId'], 'rule-1');
      expect(routed['routingPriority'], 'High');

      final fallback = buildReportDocument(
        citizenId: 'citizen-1',
        citizenName: 'Mahad Akbar',
        category: 'Pothole',
        locality: 'Model Town, Lahore',
        description: 'Deep pothole',
        source: 'photo',
        now: now,
      );
      expect(fallback['department'], 'Roads Department');
      expect(fallback['routingRuleId'], isNull);
      expect(fallback['routingPriority'], isNull);
    });
  });

  group('status mapping', () {
    test('firestore values round-trip through reportStatusFromValue', () {
      for (final status in [
        ReportStatus.submitted,
        ReportStatus.assigned,
        ReportStatus.inProgress,
        ReportStatus.awaitingVerification,
        ReportStatus.verified,
        ReportStatus.reopened,
      ]) {
        expect(reportStatusFromValue(status.firestoreValue), status);
      }
      expect(reportStatusFromValue(null), ReportStatus.submitted);
      expect(reportStatusFromValue('bogus'), ReportStatus.submitted);
    });

    test('labels for the live lifecycle', () {
      expect(ReportStatus.submitted.label, 'Submitted');
      expect(ReportStatus.assigned.label, 'Assigned');
      expect(ReportStatus.inProgress.label, 'In progress');
      expect(ReportStatus.awaitingVerification.label, 'Awaiting verification');
      expect(ReportStatus.verified.label, 'Verified');
      expect(ReportStatus.reopened.label, 'Reopened');
    });

    test('My Reports tabs bucket the live statuses', () {
      expect(ReportStatus.submitted.tab, 'Active');
      expect(ReportStatus.assigned.tab, 'Active');
      expect(ReportStatus.inProgress.tab, 'Active');
      expect(ReportStatus.reopened.tab, 'Active');
      expect(ReportStatus.awaitingVerification.tab, 'Awaiting');
      expect(ReportStatus.verified.tab, 'Verified');
    });

    test('employee task tabs bucket the live statuses', () {
      expect(ReportStatus.submitted.taskTab, 'Assigned');
      expect(ReportStatus.assigned.taskTab, 'Assigned');
      expect(ReportStatus.reopened.taskTab, 'Assigned');
      expect(ReportStatus.inProgress.taskTab, 'In progress');
      expect(ReportStatus.awaitingVerification.taskTab, 'In progress');
      expect(ReportStatus.verified.taskTab, 'Completed');
    });

    test('pill tones for the live lifecycle', () {
      expect(pillToneForStatus(ReportStatus.assigned), PillTone.green);
      expect(pillToneForStatus(ReportStatus.verified), PillTone.green);
      expect(pillToneForStatus(ReportStatus.submitted), PillTone.amber);
      expect(pillToneForStatus(ReportStatus.inProgress), PillTone.amber);
      expect(
        pillToneForStatus(ReportStatus.awaitingVerification),
        PillTone.amber,
      );
      expect(pillToneForStatus(ReportStatus.reopened), PillTone.blocked);
    });
  });

  group('buildReportDocument', () {
    test('writes the shared data model with auto-routing', () {
      final now = DateTime(2026, 12, 17, 21, 30);
      final doc = buildReportDocument(
        citizenId: 'citizen-1',
        citizenName: 'Mahad Akbar',
        category: 'Garbage',
        locality: '  Johar Town, Lahore ',
        description: '  Bin overflowing ',
        source: 'photo',
        now: now,
      );
      expect(doc['citizenId'], 'citizen-1');
      expect(doc['citizenName'], 'Mahad Akbar');
      expect(doc['category'], 'Garbage');
      expect(doc['department'], 'Sanitation');
      expect(doc['locality'], 'Johar Town, Lahore');
      expect(doc['description'], 'Bin overflowing');
      expect(doc['source'], 'photo');
      expect(doc['status'], 'submitted');
      expect(doc['severity'], isNull);
      expect(doc['assignedEmployeeId'], isNull);
      expect(doc['assignedEmployeeName'], isNull);
      expect(doc['photoUrl'], isNull);
      expect((doc['createdAt'] as Timestamp).toDate(), now);
      expect((doc['updatedAt'] as Timestamp).toDate(), now);
      final history = doc['history'] as List;
      expect(history, hasLength(1));
      final entry = history.single as Map;
      expect(entry['status'], 'submitted');
      expect(entry['by'], 'Mahad Akbar');
      expect(entry['note'], 'Report submitted');
      expect((entry['at'] as Timestamp).toDate(), now);
    });
  });

  group('reportFromDoc', () {
    test('parses a full document including history', () {
      final report = reportFromDoc('abcdefghijklmnopqrst', {
        'citizenId': 'citizen-1',
        'citizenName': 'Mahad Akbar',
        'category': 'Streetlight',
        'department': 'Street Lighting',
        'locality': 'Garden Town, Lahore',
        'description': 'Lamp out for a week',
        'source': 'manual',
        'status': 'awaiting_verification',
        'severity': 64.6,
        'assignedEmployeeId': 'employee-1',
        'assignedEmployeeName': 'Field Emp',
        'createdAt': Timestamp.fromDate(DateTime(2026, 12, 17, 9, 41)),
        'updatedAt': Timestamp.fromDate(DateTime(2026, 12, 17, 18)),
        'history': [
          {
            'status': 'submitted',
            'at': Timestamp.fromDate(DateTime(2026, 12, 17, 9, 41)),
            'by': 'Mahad Akbar',
            'note': 'Report submitted',
          },
          {
            'status': 'awaiting_verification',
            'at': Timestamp.fromDate(DateTime(2026, 12, 17, 18)),
            'by': 'Field Emp',
            'note': 'Repair proof attached; awaiting verification',
          },
        ],
        'photoUrl': null,
      }, now: DateTime(2026, 12, 17, 21));
      expect(report.shortId, 'ABCDEF');
      expect(report.title, 'Streetlight · ABCDEF');
      expect(report.status, ReportStatus.awaitingVerification);
      expect(report.source, 'Manual');
      expect(report.severity, 65);
      expect(report.locationLabel, 'Garden Town, Lahore');
      expect(report.capturedLabel, 'Today, 9:41 AM');
      expect(report.history, hasLength(2));
      expect(report.history.last.by, 'Field Emp');
    });

    test('tolerates a sparse document', () {
      final report = reportFromDoc('x1', const {});
      expect(report.status, ReportStatus.submitted);
      expect(report.severity, isNull);
      expect(report.history, isEmpty);
      expect(report.capturedLabel, 'Just now');
    });
  });

  test('sortReportsNewestFirst sorts desc with nulls last', () {
    final sorted = sortReportsNewestFirst([
      seedReport(id: 'old', createdAt: DateTime(2026, 12, 16)),
      seedReport(id: 'none', createdAt: null),
      seedReport(id: 'new', createdAt: DateTime(2026, 12, 17)),
    ]);
    expect(sorted.map((r) => r.id), ['new', 'old', 'none']);
  });

  test('formatCapturedLabel covers today, yesterday and older', () {
    final now = DateTime(2026, 12, 17, 21);
    expect(
      formatCapturedLabel(DateTime(2026, 12, 17, 9, 41), now: now),
      'Today, 9:41 AM',
    );
    expect(
      formatCapturedLabel(DateTime(2026, 12, 16, 21, 5), now: now),
      'Yesterday, 9:05 PM',
    );
    expect(
      formatCapturedLabel(DateTime(2026, 11, 2, 0, 30), now: now),
      '2 Nov 2026, 12:30 AM',
    );
  });

  test('shortReportId keeps mock ids and shortens Firestore ids', () {
    expect(shortReportId('FL-1044'), 'FL-1044');
    expect(shortReportId('abcdefghijklmnopqrst'), 'ABCDEF');
  });

  test('friendlyReportError maps permission and network failures', () {
    expect(friendlyReportError('permission-denied'), contains('permission'));
    expect(friendlyReportError('unavailable'), contains('Network error'));
    expect(reportErrorKindForCode('unavailable'), ReportErrorKind.network);
    expect(
      reportErrorKindForCode('permission-denied'),
      ReportErrorKind.permission,
    );
    expect(reportErrorKindForCode('invalid-argument'), ReportErrorKind.other);
  });

  testWidgets('photo flow submits a real report and shows its short id', (
    tester,
  ) async {
    final fake = FakeReportService();
    await tester.pumpWidget(
      wrap(PhotoAiReviewScreen(reportService: fake, profile: citizen)),
    );
    await tester.tap(find.text('Garbage'));
    await tester.pumpAndSettle();
    // Locality field is prefilled; replace it and add a description.
    await tester.enterText(find.byType(TextField).first, 'Johar Town, Lahore');
    await tester.enterText(find.byType(TextField).last, 'Bin overflowing');
    await tester.scrollUntilVisible(
      find.text('Send report'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();

    expect(fake.lastCitizenId, 'citizen-1');
    expect(fake.lastCategory, 'Garbage');
    expect(fake.lastLocality, 'Johar Town, Lahore');
    expect(fake.lastDescription, 'Bin overflowing');
    expect(fake.lastSource, 'photo');
    expect(fake.reports.single.department, 'Sanitation');
    expect(fake.reports.single.status, ReportStatus.submitted);
    expect(find.text('Report sent'), findsOneWidget);
    // Stable id generated before first submit and used as doc id.
    expect(fake.lastReportId, isNotNull);
    expect(fake.reports.single.id, fake.lastReportId);
    expect(
      find.textContaining('#${shortReportId(fake.lastReportId!)}'),
      findsOneWidget,
    );
    expect(find.textContaining('Sanitation'), findsOneWidget);
  });

  testWidgets('manual flow submits with source manual', (tester) async {
    final fake = FakeReportService();
    await tester.pumpWidget(
      wrap(PhotoNoDetectionScreen(reportService: fake, profile: citizen)),
    );
    await tester.scrollUntilVisible(
      find.text('Report manually instead'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Report manually instead'));
    await tester.pumpAndSettle();
    expect(find.text('Report manually'), findsOneWidget);
    await tester.tap(find.text('Sewage leak'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Johar Town, Lahore');
    await tester.scrollUntilVisible(
      find.text('Send report'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(fake.lastSource, 'manual');
    expect(fake.lastCategory, 'Sewage leak');
    expect(fake.reports.single.department, 'Water & Sewerage');
  });

  testWidgets('empty locality blocks sending', (tester) async {
    final fake = FakeReportService();
    await tester.pumpWidget(
      wrap(PhotoAiReviewScreen(reportService: fake, profile: citizen)),
    );
    await tester.tap(find.text('Garbage'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '   ');
    await tester.scrollUntilVisible(
      find.text('Send report'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter the area first'), findsOneWidget);
    expect(fake.reports, isEmpty);
  });

  testWidgets('leading-empty locality blocks sending', (tester) async {
    final fake = FakeReportService();
    await tester.pumpWidget(
      wrap(PhotoAiReviewScreen(reportService: fake, profile: citizen)),
    );
    await tester.tap(find.text('Garbage'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, ', Sahiwal');
    await tester.scrollUntilVisible(
      find.text('Send report'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter the area first'), findsOneWidget);
    expect(fake.reports, isEmpty);
  });

  testWidgets('create failure shows the error and stays on review', (
    tester,
  ) async {
    final fake = FakeReportService()
      ..createError = const ReportException(
        'Network error. Check your connection and try again.',
      );
    await tester.pumpWidget(
      wrap(PhotoAiReviewScreen(reportService: fake, profile: citizen)),
    );
    await tester.tap(find.text('Garbage'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Johar Town, Lahore');
    await tester.scrollUntilVisible(
      find.text('Send report'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(find.text('Could not send report'), findsOneWidget);
    expect(find.textContaining('Network error'), findsOneWidget);
    expect(find.byType(PhotoAiReviewScreen), findsOneWidget);
  });

  testWidgets('my reports streams own reports with tabs and search', (
    tester,
  ) async {
    final fake = FakeReportService([
      seedReport(
        id: 'reportsubmitted1',
        status: ReportStatus.submitted,
        createdAt: DateTime(2026, 12, 17, 10),
      ),
      seedReport(
        id: 'reportawaiting01',
        category: 'Garbage',
        status: ReportStatus.awaitingVerification,
        locality: 'Johar Town, Lahore',
        createdAt: DateTime(2026, 12, 17, 9),
      ),
      seedReport(
        id: 'reportverified01',
        category: 'Streetlight',
        status: ReportStatus.verified,
        locality: 'Garden Town, Lahore',
        createdAt: DateTime(2026, 12, 16, 9),
      ),
      // Someone else's report must not appear.
      seedReport(id: 'reportother00001', citizenId: 'citizen-2'),
    ]);
    await tester.pumpWidget(
      wrap(MyReportsScreen(reportService: fake, profile: citizen)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Pothole · REPORT'), findsOneWidget);
    expect(find.textContaining('Garbage · REPORT'), findsOneWidget);
    expect(find.text('1 report awaiting your verification'), findsOneWidget);

    // Tab label and status pill both read 'Verified'; tab is first.
    await tester.tap(find.text('Verified').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Streetlight'), findsOneWidget);
    expect(find.textContaining('Garbage'), findsNothing);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'johar');
    await tester.pumpAndSettle();
    expect(find.textContaining('Garbage'), findsOneWidget);
    expect(find.textContaining('Pothole'), findsNothing);
  });

  testWidgets('my reports live empty state', (tester) async {
    final fake = FakeReportService();
    await tester.pumpWidget(
      wrap(MyReportsScreen(reportService: fake, profile: citizen)),
    );
    await tester.pumpAndSettle();
    expect(find.text('No reports yet'), findsOneWidget);
  });

  testWidgets('citizen verifies an awaiting-verification report', (
    tester,
  ) async {
    final fake = FakeReportService([
      seedReport(
        id: 'reportawaiting01',
        status: ReportStatus.awaitingVerification,
        assignedEmployeeId: 'employee-1',
        history: [
          ReportHistoryEntry(
            status: ReportStatus.submitted,
            at: DateTime(2026, 12, 17, 9, 41),
            by: 'Mahad Akbar',
            note: 'Report submitted',
          ),
        ],
      ),
    ]);
    await tester.pumpWidget(
      wrap(MyReportsScreen(reportService: fake, profile: citizen)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Pothole'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('History'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('History'), findsOneWidget);
    expect(find.textContaining('Report submitted'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Verify repair'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('Verify repair'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Verify repair'));
    await tester.pumpAndSettle();
    expect(fake.reports.single.status, ReportStatus.verified);
    expect(fake.reports.single.history.last.status, ReportStatus.verified);
    expect(fake.reports.single.history.last.by, 'Mahad Akbar');
    expect(find.text('Verified'), findsWidgets);
  });

  testWidgets('citizen reopens an awaiting-verification report', (
    tester,
  ) async {
    final fake = FakeReportService([
      seedReport(
        id: 'reportawaiting01',
        status: ReportStatus.awaitingVerification,
        assignedEmployeeId: 'employee-1',
      ),
    ]);
    await tester.pumpWidget(
      wrap(MyReportsScreen(reportService: fake, profile: citizen)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Awaiting'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Pothole'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Reopen report'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Reopen report'));
    await tester.pumpAndSettle();
    expect(fake.reports.single.status, ReportStatus.reopened);
    expect(
      fake.reports.single.history.last.note,
      'Citizen reopened the report',
    );
  });

  testWidgets('employee starts repair and submits for verification', (
    tester,
  ) async {
    final fake = FakeReportService([
      seedReport(
        id: 'reportassigned01',
        status: ReportStatus.assigned,
        assignedEmployeeId: 'employee-1',
      ),
      // Assigned to someone else: must not appear.
      seedReport(
        id: 'reportassigned02',
        category: 'Garbage',
        status: ReportStatus.assigned,
        assignedEmployeeId: 'employee-2',
      ),
    ]);
    await tester.pumpWidget(
      wrap(EmployeeTasksScreen(reportService: fake, profile: employee)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Repair pothole'), findsOneWidget);
    expect(find.textContaining('Repair garbage'), findsNothing);

    await tester.tap(find.textContaining('Repair pothole'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Start repair'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Start repair'));
    await tester.pumpAndSettle();
    expect(fake.reports.first.status, ReportStatus.inProgress);
    expect(fake.reports.first.history.last.note, 'Repair started');

    // Live proof attachment picks a real photo; mock the picker
    // platform channel so no device gallery is involved.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/image_picker'),
          (call) async => '/tmp/fixly-proof.jpg',
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/image_picker'),
            null,
          );
    });
    await tester.scrollUntilVisible(
      find.text('Attach repair proof'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Attach repair proof'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose from gallery'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Submit for verification'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Submit for verification'));
    await tester.pumpAndSettle();
    expect(fake.reports.first.status, ReportStatus.awaitingVerification);
    expect(fake.reports.first.history.map((h) => h.status), [
      ReportStatus.inProgress,
      ReportStatus.awaitingVerification,
    ]);
    expect(find.text('Awaiting verification'), findsWidgets);
  });

  testWidgets('employee tasks live empty state', (tester) async {
    final fake = FakeReportService();
    await tester.pumpWidget(
      wrap(EmployeeTasksScreen(reportService: fake, profile: employee)),
    );
    await tester.pumpAndSettle();
    expect(find.text('No assigned tasks yet.'), findsOneWidget);
  });

  // T-25 Q1=A area-first: replaces the obsolete street-first test.
  // Matching is first-comma-segment ONLY, exactly like
  // firestore.rules validRouting.
  test('area-first exact address matches area rule, street-first does not', () {
    const rules = [
      RoutingRule(
        id: 'r1',
        locality: 'Model Town',
        category: 'Pothole',
        department: 'Sanitation',
        priority: 'High',
        active: true,
      ),
    ];
    expect(
      selectRoutingRule(
        rules,
        locality: 'Model Town, 12 Main Boulevard, Lahore',
        category: 'Pothole',
      )?.id,
      'r1',
    );
    // Street-first (pre-T25 stored form) must NOT match: rules
    // would deny the routed CREATE, so the client falls back to
    // category routing instead of inventing a match.
    expect(
      selectRoutingRule(
        rules,
        locality: '12 Main Boulevard, Model Town, Lahore',
        category: 'Pothole',
      ),
      isNull,
    );
  });

  test('conflicting priority: area rule wins, street rule never hijacks', () {
    const rules = [
      RoutingRule(
        id: 'street-high',
        locality: '12 Main Boulevard',
        category: 'Pothole',
        department: 'Street Lighting',
        priority: 'High',
        active: true,
      ),
      RoutingRule(
        id: 'area-low',
        locality: 'Model Town',
        category: 'Pothole',
        department: 'Sanitation',
        priority: 'Low',
        active: true,
      ),
      RoutingRule(
        id: 'area-high',
        locality: 'model town',
        category: 'Pothole',
        department: 'Water & Sewerage',
        priority: 'High',
        active: true,
      ),
    ];
    final selected = selectRoutingRule(
      rules,
      locality: 'Model Town, 12 Main Boulevard, Lahore',
      category: 'Pothole',
    );
    expect(selected?.id, 'area-high');
  });

  test('manual suffix after area still matches, blank locality does not', () {
    const rules = [
      RoutingRule(
        id: 'r1',
        locality: 'Kot Khadim Ali Shah',
        category: 'Garbage',
        department: 'Sanitation',
        priority: 'Normal',
        active: true,
      ),
    ];
    expect(
      selectRoutingRule(
        rules,
        locality: 'Kot Khadim Ali Shah, St #10, Sahiwal',
        category: 'Garbage',
      )?.id,
      'r1',
    );
    expect(
      selectRoutingRule(rules, locality: '   ', category: 'Garbage'),
      isNull,
    );
    expect(
      selectRoutingRule(rules, locality: ', Sahiwal', category: 'Garbage'),
      isNull,
    );
  });

  test(
    'double whitespace canonicalizes stored locality, legacy rule falls back',
    () {
      expect(normalizeLocality('  Model   Town , Lahore'), 'model   town');
      const canonicalRule = RoutingRule(
        id: 'canonical',
        locality: 'Model Town',
        category: 'Pothole',
        department: 'Sanitation',
        priority: 'High',
        active: true,
      );
      const legacyRule = RoutingRule(
        id: 'legacy',
        locality: 'Model  Town',
        category: 'Pothole',
        department: 'Sanitation',
        priority: 'High',
        active: true,
      );
      // Citizen double-space input canonicalizes before selection.
      expect(
        selectRoutingRule(
          const [canonicalRule],
          locality: '  Model   Town , Lahore',
          category: 'Pothole',
        )?.id,
        'canonical',
      );
      // A legacy double-space stored rule must not be selected:
      // Firestore would deny that routed CREATE, so category
      // fallback (null here) is the safe result.
      expect(
        selectRoutingRule(
          const [legacyRule],
          locality: 'Model Town, Lahore',
          category: 'Pothole',
        ),
        isNull,
      );
      final doc = buildReportDocument(
        citizenId: 'citizen-1',
        citizenName: 'Mahad Akbar',
        category: 'Pothole',
        locality: '  Model   Town ,  12  Main   Boulevard , Lahore ',
        description: '',
        source: 'photo',
        now: DateTime(2026, 12, 22),
      );
      // Stored first segment is single-spaced, so the Firestore
      // trim+lower key equals normalizeLocality(stored).
      expect(doc['locality'], 'Model Town, 12 Main Boulevard, Lahore');
    },
  );

  test('200-char limit: trailing segments drop, area segment survives', () {
    final area = 'A' * 50;
    final doc = buildReportDocument(
      citizenId: 'citizen-1',
      citizenName: 'Mahad Akbar',
      category: 'Pothole',
      locality: '$area, ${'B' * 100}, ${'C' * 100}',
      description: '',
      source: 'photo',
      now: DateTime(2026, 12, 22),
    );
    final stored = doc['locality'] as String;
    expect(stored.length, lessThanOrEqualTo(200));
    expect(stored, '$area, ${'B' * 100}');
    expect(normalizeLocality(stored), area.toLowerCase());
    // Area alone over the limit hard-truncates to exactly 200.
    expect(canonicalLocality('D' * 250).length, 200);
    expect(canonicalLocality('  , , '), '');
  });

  test('map pin url uses exact GPS coordinates', () {
    const report = Report(
      id: 'pin-1',
      category: 'Pothole',
      capturedLabel: 'Today',
      source: 'Dashcam',
      status: ReportStatus.assigned,
      locationLabel: 'Model Town, 12 Main Boulevard, Lahore',
      latitude: 31.4800,
      longitude: 74.3200,
    );
    expect(
      report.mapPinUrl,
      'https://www.google.com/maps/search/?api=1&query=31.48,74.32',
    );
    // Coordinate-only pin: no GPS means no pin URL, never a
    // silent address search dressed as a pin.
    const noGps = Report(
      id: 'pin-2',
      category: 'Pothole',
      capturedLabel: 'Today',
      source: 'Manual',
      status: ReportStatus.assigned,
      locationLabel: 'Model Town, 12 Main Boulevard, Lahore',
    );
    expect(noGps.mapPinUrl, isNull);
  });
}
