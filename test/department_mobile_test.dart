import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fixly/app/fixly_app.dart';
import 'package:fixly/features/auth/auth_screens.dart';
import 'package:fixly/features/department/department_shell.dart';
import 'package:fixly/models/report.dart';
import 'package:fixly/services/auth_service.dart';
import 'package:fixly/services/department_service.dart';

const officer = AuthUserProfile(
  uid: 'officer-1', name: 'Test Officer', email: 'officer@example.com',
  role: UserRole.officer, department: 'Roads Department',
);

const roadReport = Report(
  id: 'road-1', category: 'Pothole', capturedLabel: 'Today',
  source: 'Manual', status: ReportStatus.submitted,
  locationLabel: 'Sahiwal', department: 'Roads Department',
);

const unrelatedReport = Report(
  id: 'garbage-1', category: 'Garbage', capturedLabel: 'Today',
  source: 'Manual', status: ReportStatus.submitted,
  locationLabel: 'Sahiwal', department: 'Sanitation',
);

const repair = Report(
  id: 'road-2', category: 'Pothole', capturedLabel: 'Today',
  source: 'Manual', status: ReportStatus.awaitingVerification,
  locationLabel: 'Sahiwal', department: 'Roads Department',
);

class _FakeAuth extends Fake implements AuthService {
  UserRole? requiredRole;
  AuthUserProfile? restoredProfile;
  int signOutCalls = 0;

  @override
  Future<AuthUserProfile> signIn({
    required String email, required String password, required UserRole requiredRole,
  }) async {
    this.requiredRole = requiredRole;
    return officer;
  }

  @override
  Future<AuthUserProfile?> restoreSession() async => restoredProfile;

  @override
  Future<void> signOut() async {
    signOutCalls++;
  }
}

class _FakeDepartment extends Fake implements DepartmentService {
  AuthUserProfile? queriedOfficer;
  ReportStatus? target;
  DepartmentEmployee? assigned;
  String? updatedReport;

  @override
  Stream<List<Report>> watchReports(AuthUserProfile officer) {
    queriedOfficer = officer;
    return Stream.value([roadReport, unrelatedReport, repair]);
  }

  @override
  Stream<List<DepartmentEmployee>> watchEmployees(AuthUserProfile officer) {
    return Stream.value(const [
      DepartmentEmployee(uid: 'employee-1', name: 'Road Worker', department: 'Roads Department'),
      DepartmentEmployee(uid: 'employee-2', name: 'Other Worker', department: 'Sanitation'),
    ]);
  }

  @override
  Future<void> updateReport({
    required AuthUserProfile officer,
    required Report report,
    required ReportStatus target,
    DepartmentEmployee? employee,
  }) async {
    this.target = target;
    assigned = employee;
    updatedReport = report.id;
  }
}

void main() {
  test('officer parsing requires active account and an allowed department', () {
    AuthUserProfile parse(Map<String, dynamic> data, {UserRole? requiredRole}) =>
        profileFromUserDoc(
          uid: 'o', authEmail: 'o@example.com',
          data: data, requiredRole: requiredRole,
        );
    final data = {'role': 'officer', 'name': 'Officer', 'department': 'Roads Department'};
    final parsed = parse(data, requiredRole: UserRole.officer);
    expect(parsed.role, UserRole.officer);
    expect(parsed.department, 'Roads Department');
    expect(() => parse(data, requiredRole: UserRole.employee), throwsA(isA<AuthException>()));
    expect(() => parse({...data, 'status': 'disabled'}), throwsA(isA<AuthException>()));
    expect(() => parse({...data, 'department': 'Missing'}), throwsA(isA<AuthException>()));
    expect(() => parse({...data, 'role': 'admin'}), throwsA(isA<AuthException>()));
  });

  test('officer transition eligibility matches the existing rules', () {
    expect(canAssignDepartmentReport(ReportStatus.submitted), isTrue);
    expect(canAssignDepartmentReport(ReportStatus.assigned), isTrue);
    expect(canAssignDepartmentReport(ReportStatus.inProgress), isTrue);
    expect(canAssignDepartmentReport(ReportStatus.reopened), isTrue);
    expect(canAssignDepartmentReport(ReportStatus.awaitingVerification), isFalse);
    expect(canAssignDepartmentReport(ReportStatus.verified), isFalse);
  });

  void usePhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('officer sign-in routes to department and filters other departments', (tester) async {
    usePhone(tester);
    final auth = _FakeAuth();
    final data = _FakeDepartment();
    await tester.pumpWidget(MaterialApp(
      home: SignInScreen(authService: auth, departmentService: data),
    ));
    await tester.tap(find.text('Employee'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Department officer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'officer@example.com');
    await tester.enterText(find.byType(TextField).last, 'password');
    final signIn = find.text('Sign in');
    await tester.ensureVisible(signIn);
    await tester.tap(signIn);
    await tester.pumpAndSettle();
    expect(auth.requiredRole, UserRole.officer);
    expect(find.byType(DepartmentShell), findsOneWidget);
    expect(data.queriedOfficer?.department, 'Roads Department');
    expect(find.text('Roads Department'), findsOneWidget);
    expect(find.text('Reports (2)'), findsOneWidget);
    expect(find.textContaining('Garbage'), findsNothing);
    await tester.tap(find.byTooltip('Sign out'));
    await tester.pumpAndSettle();
    expect(auth.signOutCalls, 1);
    expect(find.byType(SignInScreen), findsOneWidget);
  });

  testWidgets('officer session restores into department dashboard', (tester) async {
    usePhone(tester);
    final auth = _FakeAuth()..restoredProfile = officer;
    await tester.pumpWidget(FixlyApp(authService: auth, departmentService: _FakeDepartment()));
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pumpAndSettle();
    expect(find.byType(DepartmentShell), findsOneWidget);
  });

  testWidgets('assignment shows only own department and confirms the write', (tester) async {
    usePhone(tester);
    final data = _FakeDepartment();
    await tester.pumpWidget(MaterialApp(home: DepartmentShell(
      authService: _FakeAuth(), profile: officer, departmentService: data,
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text(roadReport.title));
    await tester.pumpAndSettle();
    expect(find.text('Road Worker'), findsOneWidget);
    expect(find.text('Other Worker'), findsNothing);
    await tester.tap(find.text('Assign'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm'), findsOneWidget);
    expect(data.updatedReport, isNull);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(data.updatedReport, roadReport.id);
    expect(data.target, ReportStatus.assigned);
    expect(data.assigned?.uid, 'employee-1');
  });

  testWidgets('awaiting verification has review actions and no assignment', (tester) async {
    usePhone(tester);
    final data = _FakeDepartment();
    await tester.pumpWidget(MaterialApp(home: DepartmentShell(
      authService: _FakeAuth(), profile: officer, departmentService: data,
    )));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(repair.title));
    await tester.tap(find.text(repair.title));
    await tester.pumpAndSettle();
    expect(find.text('Assign field repair'), findsNothing);
    expect(find.text('Verify repair'), findsOneWidget);
    expect(find.text('Reopen report'), findsOneWidget);
    await tester.tap(find.text('Verify repair'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(data.target, ReportStatus.verified);
  });

  testWidgets('direct cross-department detail is blocked', (tester) async {
    final data = _FakeDepartment();
    await tester.pumpWidget(MaterialApp(home: DepartmentReportDetails(
      service: data, officer: officer, report: unrelatedReport,
    )));
    expect(find.text('This report is outside your department.'), findsOneWidget);
    expect(find.text('Assign'), findsNothing);
  });
}
