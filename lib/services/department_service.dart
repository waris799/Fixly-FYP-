import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../models/report.dart';
import '../models/user_profile.dart';
import 'report_service.dart';

class DepartmentEmployee {
  const DepartmentEmployee({
    required this.uid,
    required this.name,
    required this.department,
  });

  final String uid;
  final String name;
  final String department;
}

/// Web parity (Department.tsx decide + reports.ts verify/reject):
/// reopening requires a nonblank note so the field team knows what
/// to fix; verifying keeps the note optional. The trimmed note is
/// preserved exactly in the history entry, max 500 chars (rules
/// history note bound). Blank verify falls back to the web default.
String departmentReviewNote(ReportStatus target, String? note) {
  final trimmed = (note ?? '').trim();
  if (trimmed.length > 500) {
    throw const ReportException(
      'Keep the note to 500 characters or fewer.',
    );
  }
  if (target == ReportStatus.reopened && trimmed.isEmpty) {
    throw const ReportException(
      'Add a note explaining why the repair is being rejected, '
      'so the field team knows what to fix.',
    );
  }
  if (trimmed.isNotEmpty) return trimmed;
  return 'Repair verified by department officer';
}

bool canAssignDepartmentReport(ReportStatus status) => const {
  ReportStatus.submitted,
  ReportStatus.assigned,
  ReportStatus.inProgress,
  ReportStatus.reopened,
}.contains(status);

abstract class DepartmentService {
  Stream<List<Report>> watchReports(AuthUserProfile officer);
  Stream<List<DepartmentEmployee>> watchEmployees(AuthUserProfile officer);

  /// Uses the selected report as a concurrency guard. A changed report
  /// must be refreshed before a new assignment or review is attempted.
  Future<void> updateReport({
    required AuthUserProfile officer,
    required Report report,
    required ReportStatus target,
    DepartmentEmployee? employee,
    String? note,
  });
}

/// Uses the existing department-scoped Firestore rules and document schema.
/// No new endpoints, roles, collections or rule privileges are needed.
class FirebaseDepartmentService implements DepartmentService {
  FirebaseDepartmentService({FirebaseFirestore? firestore, FirebaseAuth? auth})
    : _firestoreOverride = firestore,
      _authOverride = auth;

  final FirebaseFirestore? _firestoreOverride;
  final FirebaseAuth? _authOverride;

  FirebaseFirestore get _db => _firestoreOverride ?? FirebaseFirestore.instance;
  FirebaseAuth get _auth => _authOverride ?? FirebaseAuth.instance;

  String _department(AuthUserProfile officer) {
    final department = officer.department;
    if (officer.role != UserRole.officer ||
        !mobileDepartments.contains(department) ||
        _auth.currentUser?.uid != officer.uid) {
      throw const ReportException(
        'Your officer session has no valid department. Sign in again.',
      );
    }
    return department!;
  }

  @override
  Stream<List<Report>> watchReports(AuthUserProfile officer) async* {
    final department = _department(officer);
    yield* _db.collection('reports')
        .where('department', isEqualTo: department)
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
          // Do not present cached department data or pending writes as live.
          if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
            throw const ReportException('Live reports are unavailable. Check your connection.');
          }
          return sortReportsNewestFirst([
            for (final doc in snapshot.docs) reportFromDoc(doc.id, doc.data()),
          ]);
        });
  }

  @override
  Stream<List<DepartmentEmployee>> watchEmployees(AuthUserProfile officer) async* {
    final department = _department(officer);
    yield* _db.collection('users')
        .where('department', isEqualTo: department)
        .where('role', isEqualTo: 'employee')
        .snapshots(includeMetadataChanges: true)
        .map((snapshot) {
          if (snapshot.metadata.isFromCache || snapshot.metadata.hasPendingWrites) {
            throw const ReportException('Live employee list is unavailable. Check your connection.');
          }
          final employees = <DepartmentEmployee>[];
          for (final doc in snapshot.docs) {
            final data = doc.data();
            final name = data['name'];
            if (name is String && name.trim().isNotEmpty && name.length <= 100 &&
                (!data.containsKey('status') || data['status'] == 'active')) {
              employees.add(DepartmentEmployee(uid: doc.id, name: name, department: department));
            }
          }
          employees.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
          return employees;
        });
  }

  @override
  Future<void> updateReport({
    required AuthUserProfile officer,
    required Report report,
    required ReportStatus target,
    DepartmentEmployee? employee,
    String? note,
  }) async {
    final department = _department(officer);
    final assignment = target == ReportStatus.assigned &&
        canAssignDepartmentReport(report.status);
    final review = report.status == ReportStatus.awaitingVerification &&
        const {ReportStatus.verified, ReportStatus.reopened}.contains(target);
    if (report.department != department ||
        (!assignment && !review) ||
        (assignment && (employee == null || employee.department != department)) ||
        (review && employee != null)) {
      throw const ReportException('This report action is not allowed.');
    }
    final reviewNote = review ? departmentReviewNote(target, note) : null;
    final reportRef = _db.collection('reports').doc(report.id);
    try {
      await _db.runTransaction((transaction) async {
        final officerDoc = await transaction.get(_db.collection('users').doc(officer.uid));
        final actor = officerDoc.data();
        final current = (await transaction.get(reportRef)).data();
        if (actor == null || actor['role'] != 'officer' ||
            actor['department'] != department ||
            (actor.containsKey('status') && actor['status'] != 'active')) {
          throw const ReportException('Your officer access changed. Sign in again.');
        }
        if (current == null ||
            current['department'] != department ||
            current['status'] != report.status.firestoreValue ||
            current['assignedEmployeeId'] != report.assignedEmployeeId) {
          throw const ReportException('The report changed. Return to the live list and try again.');
        }
        final history = current['history'];
        if (history is! List || history.length >= 20) {
          throw const ReportException('This report cannot accept another history entry. Contact the administrator.');
        }
        String? employeeName;
        if (assignment) {
          final selected = employee!;
          final doc = await transaction.get(_db.collection('users').doc(selected.uid));
          final data = doc.data();
          final name = data?['name'];
          if (data == null || data['role'] != 'employee' ||
              data['department'] != department ||
              (data.containsKey('status') && data['status'] != 'active') ||
              name is! String || name.trim().isEmpty || name.length > 100) {
            throw const ReportException('This employee is no longer available for assignment.');
          }
          employeeName = name;
        }
        final rawName = actor['name'];
        final actorName = rawName is String && rawName.trim().isNotEmpty && rawName.length <= 100
            ? rawName : officer.uid;
        final historyNote = assignment
            ? 'Assigned to $employeeName'
            : reviewNote!;
        transaction.update(reportRef, {
          'status': target.firestoreValue,
          if (assignment) 'assignedEmployeeId': employee!.uid,
          if (assignment) 'assignedEmployeeName': employeeName,
          'updatedAt': FieldValue.serverTimestamp(),
          'history': FieldValue.arrayUnion([
            buildHistoryEntry(
              status: target,
              by: actorName,
              byUid: officer.uid,
              note: historyNote,
              now: DateTime.now(),
            ),
          ]),
        });
      });
    } on FirebaseException catch (e) {
      throw ReportException(friendlyReportError(e.code));
    }
  }
}
