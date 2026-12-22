import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fixly/core/theme.dart';
import 'package:fixly/features/employee/employee_shell.dart';
import 'package:fixly/models/report.dart';
import 'package:fixly/services/auth_service.dart';
import 'package:fixly/services/report_service.dart';

const _employee = AuthUserProfile(
  uid: 'employee-1',
  name: 'Field Emp',
  email: 'emp@b.com',
  role: UserRole.employee,
);

Report _task(ReportStatus status) => Report(
  id: 'reportassigned01',
  category: 'Pothole',
  capturedLabel: 'Today, 9:41 AM',
  source: 'Photo',
  status: status,
  locationLabel: 'Model Town, Lahore',
  department: 'Roads Department',
  assignedEmployeeId: 'employee-1',
);

/// Scripted [ReportService]: each watchEmployeeTasks call consumes
/// the next scripted stream, so a test can prove Retry creates a
/// fresh subscription instead of reusing the failed stream.
class _ScriptedReportService implements ReportService {
  _ScriptedReportService(this._scripts);

  final List<Stream<List<Report>>> _scripts;
  int watchCalls = 0;

  @override
  Stream<List<Report>> watchEmployeeTasks(String uid) {
    final index = watchCalls++;
    return _scripts[index < _scripts.length ? index : _scripts.length - 1];
  }

  @override
  Stream<List<Report>> watchMyReports(String uid) => throw UnimplementedError();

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
  }) => throw UnimplementedError();

  @override
  Future<void> updateStatus({
    required String id,
    required ReportStatus status,
    required String by,
    required String byUid,
    String? note,
  }) => throw UnimplementedError();
}

Widget _wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildFixlyTheme(),
  home: Scaffold(body: child),
);

FirebaseException _firestoreError(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

void main() {
  group('describeEmployeeTasksError', () {
    test('permission-denied is permission, not a connection error', () {
      final info = describeEmployeeTasksError(
        _firestoreError('permission-denied'),
      );
      expect(info.kind, EmployeeTasksErrorKind.permission);
      expect(info.code, 'permission-denied');
      expect(info.message, contains('permission'));
      expect(info.diagnostic, contains('permission-denied'));
    });

    test('failed-precondition is the index/setup class', () {
      final info = describeEmployeeTasksError(
        _firestoreError('failed-precondition'),
      );
      expect(info.kind, EmployeeTasksErrorKind.indexMissing);
      expect(info.code, 'failed-precondition');
    });

    test('unavailable is network', () {
      final info = describeEmployeeTasksError(_firestoreError('unavailable'));
      expect(info.kind, EmployeeTasksErrorKind.network);
      expect(info.code, 'unavailable');
    });

    test('decoder/type failure is data, distinct from permission', () {
      // reportFromDoc bad casts surface as TypeError.
      Object? decoderError;
      try {
        final dynamic bad = 'not-a-number';
        expect(bad as num, isA<num>());
      } on TypeError catch (e) {
        decoderError = e;
      }
      expect(decoderError, isA<TypeError>());
      final info = describeEmployeeTasksError(decoderError!);
      expect(info.kind, EmployeeTasksErrorKind.data);
      expect(info.code, isNull);
    });

    test('unknown errors stay unknown with their code when present', () {
      final info = describeEmployeeTasksError(_firestoreError('internal'));
      expect(info.kind, EmployeeTasksErrorKind.unknown);
      expect(info.code, 'internal');
      expect(
        describeEmployeeTasksError(StateError('boom')).kind,
        EmployeeTasksErrorKind.unknown,
      );
    });

    test('ReportException code wins over its kind', () {
      final info = describeEmployeeTasksError(
        const ReportException(
          'denied',
          kind: ReportErrorKind.other,
          code: 'permission-denied',
        ),
      );
      expect(info.kind, EmployeeTasksErrorKind.permission);
    });
  });

  test('empty messages are distinct per tab', () {
    expect(employeeTasksEmptyMessage('Assigned'), 'No assigned tasks yet.');
    expect(employeeTasksEmptyMessage('In progress'), 'No tasks in progress.');
    expect(employeeTasksEmptyMessage('Completed'), 'No completed tasks yet.');
  });

  testWidgets('error shows diagnostic code and retry, not empty', (
    tester,
  ) async {
    final fake = _ScriptedReportService([
      Stream.error(_firestoreError('permission-denied')),
    ]);
    await tester.pumpWidget(
      _wrap(EmployeeTasksScreen(reportService: fake, profile: _employee)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Tasks unavailable'), findsOneWidget);
    expect(find.textContaining('permission-denied'), findsOneWidget);
    expect(find.textContaining('attempt 1'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('No assigned tasks yet.'), findsNothing);
  });

  testWidgets('retry re-subscribes and recovers to the task list', (
    tester,
  ) async {
    final fake = _ScriptedReportService([
      Stream.error(_firestoreError('unavailable')),
      Stream.value([_task(ReportStatus.assigned)]),
    ]);
    await tester.pumpWidget(
      _wrap(EmployeeTasksScreen(reportService: fake, profile: _employee)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Tasks unavailable'), findsOneWidget);
    expect(fake.watchCalls, 1);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    // A fresh watchEmployeeTasks call = a fresh subscription.
    expect(fake.watchCalls, 2);
    expect(find.textContaining('Repair pothole'), findsOneWidget);
    expect(find.text('Tasks unavailable'), findsNothing);
  });

  testWidgets('retry that fails again shows the new attempt', (tester) async {
    final fake = _ScriptedReportService([
      Stream.error(_firestoreError('unavailable')),
      Stream.error(_firestoreError('permission-denied')),
    ]);
    await tester.pumpWidget(
      _wrap(EmployeeTasksScreen(reportService: fake, profile: _employee)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(fake.watchCalls, 2);
    expect(find.textContaining('permission-denied'), findsOneWidget);
    expect(find.textContaining('attempt 2'), findsOneWidget);
  });

  testWidgets('empty tabs show empty, never error', (tester) async {
    final fake = _ScriptedReportService([
      Stream.value([_task(ReportStatus.assigned)]),
    ]);
    await tester.pumpWidget(
      _wrap(EmployeeTasksScreen(reportService: fake, profile: _employee)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Repair pothole'), findsOneWidget);

    await tester.tap(find.text('In progress'));
    await tester.pumpAndSettle();
    expect(find.text('No tasks in progress.'), findsOneWidget);
    expect(find.text('Tasks unavailable'), findsNothing);

    await tester.tap(find.text('Completed'));
    await tester.pumpAndSettle();
    expect(find.text('No completed tasks yet.'), findsOneWidget);
    expect(find.text('Tasks unavailable'), findsNothing);
  });

  testWidgets('truly empty stream shows assigned empty, not error', (
    tester,
  ) async {
    final fake = _ScriptedReportService([Stream.value(const [])]);
    await tester.pumpWidget(
      _wrap(EmployeeTasksScreen(reportService: fake, profile: _employee)),
    );
    await tester.pumpAndSettle();
    expect(find.text('No assigned tasks yet.'), findsOneWidget);
    expect(find.text('Tasks unavailable'), findsNothing);
  });
}
