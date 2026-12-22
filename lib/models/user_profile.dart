/// Roles stored on Firestore `users/{uid}` documents.
/// System administrator accounts remain web-only.
enum UserRole { citizen, employee, officer }

extension UserRoleX on UserRole {
  String get firestoreValue => name;

  String get label => switch (this) {
    UserRole.citizen => 'Citizen',
    UserRole.employee => 'Employee',
    UserRole.officer => 'Department officer',
  };
}

/// Keep in sync with the department allowlist in firestore.rules.
const mobileDepartments = [
  'Roads Department',
  'Sanitation',
  'Street Lighting',
  'Water & Sewerage',
];

/// Identity plus Firestore role and department (when present).
class AuthUserProfile {
  const AuthUserProfile({
    required this.uid,
    required this.name,
    required this.email,
    required this.role,
    this.department,
  });

  final String uid;
  final String name;
  final String email;
  final UserRole role;
  final String? department;
}
