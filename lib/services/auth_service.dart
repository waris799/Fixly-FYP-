import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../models/user_profile.dart';

export '../models/user_profile.dart';

/// User-facing auth failure. [message] is safe to show in the UI as-is.
class AuthException implements Exception {
  const AuthException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Auth operations the screens depend on.
///
/// Screens take an optional [AuthService]; the real app injects
/// [FirebaseAuthService] from `main()`, tests inject a fake, so widget
/// tests never touch Firebase.
abstract class AuthService {
  /// Signs in and verifies the Firestore role matches [requiredRole]
  /// (the tab the user picked). On a missing profile or role mismatch
  /// the session is signed back out and an [AuthException] is thrown.
  Future<AuthUserProfile> signIn({
    required String email,
    required String password,
    required UserRole requiredRole,
  });

  /// Creates a citizen account: Firebase Auth user plus a
  /// `users/{uid}` document with role `citizen`. Employee accounts
  /// are created by the department administrator, never in the app.
  Future<AuthUserProfile> signUpCitizen({
    required String name,
    required String email,
    required String password,
  });

  /// Citizen Google sign-in. Returns null when the user cancels the
  /// account picker.
  ///
  /// Role rules (the Firestore `users/{uid}` document governs):
  /// - no document yet: create one with role `citizen` and sign in
  ///   as a citizen (self-signup via Google);
  /// - existing `citizen`/`employee` document: sign in with that
  ///   role, so an employee who taps the Google button still lands
  ///   in the employee shell;
  /// - officer accounts use the staff email/password sign-in;
  ///   admin/invalid roles remain rejected.
  Future<AuthUserProfile?> signInWithGoogle();

  Future<void> sendPasswordResetEmail(String email);

  Future<void> signOut();

  /// Profile of the persisted session, or null when signed out.
  /// A session whose profile document is missing/invalid is signed
  /// out and reported as an [AuthException].
  Future<AuthUserProfile?> restoreSession();
}

/// Builds a profile from a `users/{uid}` document, enforcing the
/// missing-document and role-mismatch rules. Pure, so it is unit
/// tested without Firebase.
AuthUserProfile profileFromUserDoc({
  required String uid,
  required String? authEmail,
  required Map<String, dynamic>? data,
  UserRole? requiredRole,
}) {
  if (data == null) {
    throw const AuthException(
      'Your account profile is missing, so we cannot sign you in. '
      'Please contact support or your department administrator.',
    );
  }
  if (data.containsKey('status') && data['status'] != 'active') {
    throw const AuthException('This account has been disabled. Contact your administrator.');
  }
  final role = switch (data['role']) {
    'citizen' => UserRole.citizen,
    'employee' => UserRole.employee,
    'officer' => UserRole.officer,
    _ => null,
  };
  if (role == null) {
    throw const AuthException(
      'Your account profile has no valid role, so we cannot sign you in. '
      'Please contact support or your department administrator.',
    );
  }
  final department = data['department'];
  if (role == UserRole.officer && !mobileDepartments.contains(department)) {
    throw const AuthException('Your officer account has no valid department. Contact your administrator.');
  }
  // Staff tabs are interchangeable: an officer who signs in from the
  // Employee tab (or a field employee from Department officer) routes
  // by the profile role, so a wrong subtab never blocks a valid staff
  // login. Citizen vs staff mismatch is still rejected.
  final staffTab = requiredRole == UserRole.employee ||
      requiredRole == UserRole.officer;
  final staffRole = role == UserRole.employee || role == UserRole.officer;
  if (requiredRole != null && role != requiredRole && !(staffTab && staffRole)) {
    final signInHint = role == UserRole.officer
        ? 'Use the Employee tab, then select Department officer.'
        : 'Use the ${role.label} tab to sign in.';
    throw AuthException(
      'This account is registered as a ${role.label.toLowerCase()} account. '
      '$signInHint',
    );
  }
  final name = (data['name'] as String?)?.trim() ?? '';
  final email = (data['email'] as String?)?.trim();
  return AuthUserProfile(
    uid: uid,
    name: name,
    email: (email == null || email.isEmpty) ? (authEmail ?? '') : email,
    role: role,
    department: department is String ? department : null,
  );
}

/// Outcome of resolving a Google sign-in against `users/{uid}`:
/// the [profile] to route by, and whether the caller must first
/// create the citizen profile document ([createCitizenDoc]).
class GoogleProfileResolution {
  const GoogleProfileResolution({
    required this.profile,
    required this.createCitizenDoc,
  });

  final AuthUserProfile profile;
  final bool createCitizenDoc;
}

/// Pure Google role resolution (see [AuthService.signInWithGoogle]
/// for the rules). Throws [AuthException] for officer/admin Google sign-in or
/// invalid roles; the caller signs the session back out.
GoogleProfileResolution resolveGoogleProfile({
  required String uid,
  required String? authName,
  required String? authEmail,
  required Map<String, dynamic>? data,
}) {
  if (data == null) {
    final email = authEmail ?? '';
    final name = (authName?.trim().isNotEmpty ?? false)
        ? authName!.trim()
        : email.split('@').first;
    return GoogleProfileResolution(
      profile: AuthUserProfile(
        uid: uid,
        name: name,
        email: email,
        role: UserRole.citizen,
      ),
      createCitizenDoc: true,
    );
  }
  final roleValue = data['role'];
  if (roleValue == 'officer') {
    throw const AuthException(
      'Use the Employee tab, select Department officer, and sign in with email and password.',
    );
  }
  if (roleValue == 'admin') {
    throw const AuthException(
      'This is a system administrator account. '
      'Use the Fixly web dashboard to sign in.',
    );
  }
  // citizen/employee route by the document; anything else is the
  // invalid-role error from profileFromUserDoc.
  return GoogleProfileResolution(
    profile: profileFromUserDoc(uid: uid, authEmail: authEmail, data: data),
    createCitizenDoc: false,
  );
}

/// Friendly UI message for a Firebase Auth error [code]. Pure and
/// unit tested.
String friendlyFirebaseAuthError(String code) {
  return switch (code) {
    'invalid-email' => 'Enter a valid email address.',
    'user-not-found' =>
      'No account found for this email. '
          'Check the email or create an account.',
    'wrong-password' || 'invalid-credential' =>
      'Incorrect email or password. Check your details and try again.',
    'email-already-in-use' =>
      'An account already exists for this email. Try signing in instead.',
    'weak-password' => 'That password is too weak. Use at least 6 characters.',
    'missing-password' => 'Enter your password.',
    'network-request-failed' =>
      'Network error. Check your connection and try again.',
    'too-many-requests' =>
      'Too many attempts. Wait a little while and try again.',
    'user-disabled' =>
      'This account has been disabled. '
          'Contact support or your department administrator.',
    'operation-not-allowed' =>
      'This sign-in method is not enabled for this app yet. '
          'Contact support.',
    'account-exists-with-different-credential' =>
      'An account already exists for this email with a different '
          'sign-in method. Sign in with email and password instead.',
    _ => 'Something went wrong. Please try again.',
  };
}

String _friendlyFirestoreError(String code) {
  return switch (code) {
    'unavailable' || 'deadline-exceeded' =>
      'Network error. Check your connection and try again.',
    'permission-denied' =>
      'Your account does not have permission to do that. '
          'Contact support or your department administrator.',
    _ => 'Something went wrong. Please try again.',
  };
}

/// Google account details needed to build a Firebase credential.
/// Abstracted so tests never invoke the platform sign-in UI.
class GoogleAccountInfo {
  const GoogleAccountInfo({required this.idToken, this.name, this.email});

  final String idToken;
  final String? name;
  final String? email;
}

/// Platform Google sign-in. Returns null when the user cancels.
abstract class GoogleSignInGateway {
  Future<GoogleAccountInfo?> signIn();
  Future<void> signOut();
}

/// Real gateway backed by google_sign_in v7.
///
/// `serverClientId` (the web OAuth client id from the Firebase
/// console) can be supplied at build time with
/// `--dart-define=GOOGLE_SERVER_CLIENT_ID=...`; without it Android
/// may return no ID token until the Google provider is enabled in
/// the fixly-691c0 console and a fresh google-services.json (with
/// OAuth clients) is in place. That case surfaces as a clear
/// [AuthException], not a crash.
class PluginGoogleSignInGateway implements GoogleSignInGateway {
  PluginGoogleSignInGateway({GoogleSignIn? googleSignIn})
    : _googleSignIn = googleSignIn ?? GoogleSignIn.instance;

  static const _serverClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
  );

  final GoogleSignIn _googleSignIn;
  bool _initialized = false;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    await _googleSignIn.initialize(
      serverClientId: _serverClientId.isEmpty ? null : _serverClientId,
    );
    _initialized = true;
  }

  @override
  Future<GoogleAccountInfo?> signIn() async {
    try {
      await _ensureInitialized();
      final account = await _googleSignIn.authenticate();
      final idToken = account.authentication.idToken;
      if (idToken == null || idToken.isEmpty) {
        throw const AuthException(
          'Google sign-in is not fully configured for this app yet. '
          'Sign in with email and password instead.',
        );
      }
      return GoogleAccountInfo(
        idToken: idToken,
        name: account.displayName,
        email: account.email,
      );
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled ||
          e.code == GoogleSignInExceptionCode.interrupted) {
        return null;
      }
      throw const AuthException(
        'Google sign-in could not be completed. '
        'Check your connection and try again, or use email sign-in.',
      );
    }
  }

  @override
  Future<void> signOut() async {
    if (!_initialized) return;
    try {
      await _googleSignIn.signOut();
    } catch (_) {
      // Best effort: the Firebase session is what gates the app.
    }
  }
}

/// Real implementation backed by Firebase Auth + Cloud Firestore
/// (project fixly-691c0, Spark plan).
///
/// Constructing it does not touch Firebase: the SDK singletons are
/// resolved lazily inside each call, so pumping screens that default
/// to this service in tests is safe as long as no auth action runs.
class FirebaseAuthService implements AuthService {
  FirebaseAuthService({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    GoogleSignInGateway? googleGateway,
  }) : _authOverride = auth,
       _firestoreOverride = firestore,
       _googleGateway = googleGateway ?? PluginGoogleSignInGateway();

  final FirebaseAuth? _authOverride;
  final FirebaseFirestore? _firestoreOverride;
  final GoogleSignInGateway _googleGateway;

  FirebaseAuth get _auth => _authOverride ?? FirebaseAuth.instance;
  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>> get _users =>
      _firestore.collection('users');

  @override
  Future<AuthUserProfile> signIn({
    required String email,
    required String password,
    required UserRole requiredRole,
  }) async {
    try {
      final credential = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        throw const AuthException('Sign-in failed. Please try again.');
      }
      final doc = await _users.doc(user.uid).get();
      return profileFromUserDoc(
        uid: user.uid,
        authEmail: user.email,
        data: doc.data(),
        requiredRole: requiredRole,
      );
    } on AuthException {
      // Missing profile or wrong tab: do not leave a live session.
      await _signOutQuietly();
      rethrow;
    } on FirebaseAuthException catch (e) {
      throw AuthException(friendlyFirebaseAuthError(e.code));
    } on FirebaseException catch (e) {
      await _signOutQuietly();
      throw AuthException(_friendlyFirestoreError(e.code));
    }
  }

  @override
  Future<AuthUserProfile> signUpCitizen({
    required String name,
    required String email,
    required String password,
  }) async {
    final trimmedName = name.trim();
    final trimmedEmail = email.trim();
    User? user;
    try {
      final credential = await _auth.createUserWithEmailAndPassword(
        email: trimmedEmail,
        password: password,
      );
      user = credential.user;
      if (user == null) {
        throw const AuthException('Account creation failed. Please try again.');
      }
      await _users.doc(user.uid).set({
        'name': trimmedName,
        'email': trimmedEmail,
        'role': UserRole.citizen.firestoreValue,
        'createdAt': FieldValue.serverTimestamp(),
      });
      // Best effort: the Firestore document is the source of truth.
      try {
        await user.updateDisplayName(trimmedName);
      } on FirebaseException {
        // Ignore; profile name already saved in Firestore.
      }
      return AuthUserProfile(
        uid: user.uid,
        name: trimmedName,
        email: trimmedEmail,
        role: UserRole.citizen,
      );
    } on FirebaseAuthException catch (e) {
      throw AuthException(friendlyFirebaseAuthError(e.code));
    } on FirebaseException catch (e) {
      // Auth user exists but the profile write failed: roll the
      // account back so the user can retry with the same email.
      if (user != null) {
        try {
          await user.delete();
        } on FirebaseException {
          await _signOutQuietly();
        }
      }
      throw AuthException(
        'Your account could not be set up. '
        '${_friendlyFirestoreError(e.code)}',
      );
    }
  }

  @override
  Future<AuthUserProfile?> signInWithGoogle() async {
    final account = await _googleGateway.signIn();
    if (account == null) return null; // User cancelled the picker.
    try {
      final credential = GoogleAuthProvider.credential(
        idToken: account.idToken,
      );
      final result = await _auth.signInWithCredential(credential);
      final user = result.user;
      if (user == null) {
        throw const AuthException('Google sign-in failed. Please try again.');
      }
      final doc = await _users.doc(user.uid).get();
      final resolution = resolveGoogleProfile(
        uid: user.uid,
        authName: user.displayName ?? account.name,
        authEmail: user.email ?? account.email,
        data: doc.data(),
      );
      if (resolution.createCitizenDoc) {
        await _users.doc(user.uid).set({
          'name': resolution.profile.name,
          'email': resolution.profile.email,
          'role': UserRole.citizen.firestoreValue,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
      return resolution.profile;
    } on AuthException {
      // Officer/admin or invalid role: do not leave a live session.
      await _signOutQuietly();
      rethrow;
    } on FirebaseAuthException catch (e) {
      await _signOutQuietly();
      throw AuthException(friendlyFirebaseAuthError(e.code));
    } on FirebaseException catch (e) {
      await _signOutQuietly();
      throw AuthException(_friendlyFirestoreError(e.code));
    }
  }

  @override
  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (e) {
      throw AuthException(friendlyFirebaseAuthError(e.code));
    } on FirebaseException catch (e) {
      throw AuthException(_friendlyFirestoreError(e.code));
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _auth.signOut();
    } on FirebaseException catch (e) {
      throw AuthException(_friendlyFirestoreError(e.code));
    } finally {
      await _googleGateway.signOut();
    }
  }

  @override
  Future<AuthUserProfile?> restoreSession() async {
    final User? user;
    try {
      user = _auth.currentUser;
    } on FirebaseException catch (e) {
      throw AuthException(_friendlyFirestoreError(e.code));
    }
    if (user == null) return null;
    try {
      final doc = await _users.doc(user.uid).get();
      return profileFromUserDoc(
        uid: user.uid,
        authEmail: user.email,
        data: doc.data(),
      );
    } on AuthException {
      await _signOutQuietly();
      rethrow;
    } on FirebaseException catch (e) {
      throw AuthException(_friendlyFirestoreError(e.code));
    }
  }

  Future<void> _signOutQuietly() async {
    try {
      await _auth.signOut();
    } on FirebaseException {
      // Best effort only; the original error is what the UI shows.
    }
    await _googleGateway.signOut();
  }
}
