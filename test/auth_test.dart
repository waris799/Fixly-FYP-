import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fixly/app/fixly_app.dart';
import 'package:fixly/features/auth/auth_screens.dart';
import 'package:fixly/features/auth/splash_screen.dart';
import 'package:fixly/features/citizen/citizen_shell.dart';
import 'package:fixly/features/employee/employee_shell.dart';
import 'package:fixly/services/auth_service.dart';
import 'package:fixly/core/theme.dart';

/// In-memory [AuthService] fake: tests never touch Firebase.
class FakeAuthService implements AuthService {
  FakeAuthService({this.restoredProfile});

  AuthUserProfile? restoredProfile;
  AuthException? signInError;
  AuthException? signUpError;
  AuthException? resetError;

  /// Google outcome: profile to return, or null for user-cancelled.
  AuthUserProfile? googleProfile;
  AuthException? googleError;
  int googleCalls = 0;

  int signInCalls = 0;
  int signUpCalls = 0;
  int signOutCalls = 0;
  String? lastSignUpName;
  String? lastSignUpEmail;
  String? lastResetEmail;
  UserRole? lastRequiredRole;

  @override
  Future<AuthUserProfile> signIn({
    required String email,
    required String password,
    required UserRole requiredRole,
  }) async {
    signInCalls++;
    lastRequiredRole = requiredRole;
    if (signInError != null) throw signInError!;
    return AuthUserProfile(
      uid: 'uid-1',
      name: 'Test User',
      email: email,
      role: requiredRole,
    );
  }

  @override
  Future<AuthUserProfile> signUpCitizen({
    required String name,
    required String email,
    required String password,
  }) async {
    signUpCalls++;
    lastSignUpName = name;
    lastSignUpEmail = email;
    if (signUpError != null) throw signUpError!;
    return AuthUserProfile(
      uid: 'uid-2',
      name: name,
      email: email,
      role: UserRole.citizen,
    );
  }

  @override
  Future<AuthUserProfile?> signInWithGoogle() async {
    googleCalls++;
    if (googleError != null) throw googleError!;
    return googleProfile;
  }

  @override
  Future<void> sendPasswordResetEmail(String email) async {
    lastResetEmail = email;
    if (resetError != null) throw resetError!;
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    restoredProfile = null;
  }

  @override
  Future<AuthUserProfile?> restoreSession() async => restoredProfile;
}

Widget wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildFixlyTheme(),
  home: child,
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

  group('profileFromUserDoc', () {
    test('missing document is a clear error', () {
      expect(
        () => profileFromUserDoc(uid: 'u', authEmail: 'a@b.com', data: null),
        throwsA(
          isA<AuthException>().having(
            (e) => e.message,
            'message',
            contains('profile is missing'),
          ),
        ),
      );
    });

    test('role mismatch names the correct tab', () {
      expect(
        () => profileFromUserDoc(
          uid: 'u',
          authEmail: 'a@b.com',
          data: {'name': 'A', 'email': 'a@b.com', 'role': 'citizen'},
          requiredRole: UserRole.employee,
        ),
        throwsA(
          isA<AuthException>().having(
            (e) => e.message,
            'message',
            contains('Use the Citizen tab'),
          ),
        ),
      );
    });

    test('valid employee document builds profile', () {
      final profile = profileFromUserDoc(
        uid: 'u',
        authEmail: 'a@b.com',
        data: {'name': 'Emp', 'email': 'e@b.com', 'role': 'employee'},
        requiredRole: UserRole.employee,
      );
      expect(profile.role, UserRole.employee);
      expect(profile.name, 'Emp');
      expect(profile.email, 'e@b.com');
    });
  });

  group('friendlyFirebaseAuthError', () {
    test('maps the common codes to friendly messages', () {
      expect(
        friendlyFirebaseAuthError('wrong-password'),
        contains('Incorrect email or password'),
      );
      expect(
        friendlyFirebaseAuthError('user-not-found'),
        contains('No account found'),
      );
      expect(
        friendlyFirebaseAuthError('email-already-in-use'),
        contains('already exists'),
      );
      expect(friendlyFirebaseAuthError('weak-password'), contains('too weak'));
      expect(
        friendlyFirebaseAuthError('network-request-failed'),
        contains('Network error'),
      );
    });
  });

  testWidgets('citizen sign-in routes to citizen shell', (tester) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    await tester.enterText(find.byType(TextField).first, 'a@b.com');
    await tester.enterText(find.byType(TextField).last, 'secret1');
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(fake.signInCalls, 1);
    expect(fake.lastRequiredRole, UserRole.citizen);
    expect(find.byType(CitizenShell), findsOneWidget);
  });

  testWidgets('employee tab sign-in routes to employee shell', (tester) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    await tester.tap(find.text('Employee'));
    await tester.pumpAndSettle();
    expect(find.text('Employee email'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'emp@b.com');
    await tester.enterText(find.byType(TextField).last, 'secret1');
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(fake.lastRequiredRole, UserRole.employee);
    expect(find.byType(EmployeeShell), findsOneWidget);
  });

  testWidgets('sign-in failure shows error and stays on sign-in', (
    tester,
  ) async {
    final fake = FakeAuthService()
      ..signInError = const AuthException(
        'Incorrect email or password. Check your details and try again.',
      );
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    await tester.enterText(find.byType(TextField).first, 'a@b.com');
    await tester.enterText(find.byType(TextField).last, 'wrong');
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Could not sign in'), findsOneWidget);
    // S9: generic error, and BOTH fields are cleared.
    expect(find.text(loginFailureMessage), findsOneWidget);
    expect(find.textContaining('Incorrect email or password'), findsNothing);
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect(fields.first.controller!.text, isEmpty);
    expect(fields.last.controller!.text, isEmpty);
    expect(find.byType(SignInScreen), findsOneWidget);
  });

  testWidgets('empty sign-in validates without calling the service', (
    tester,
  ) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(wrap(SignInScreen(authService: fake)));
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    expect(fake.signInCalls, 0);
  });

  testWidgets('citizen sign-up creates account and routes home', (
    tester,
  ) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(wrap(SignUpScreen(authService: fake)));
    await tester.enterText(find.byType(TextField).at(0), 'Mahad Akbar');
    await tester.enterText(find.byType(TextField).at(1), 'a@b.com');
    await tester.enterText(find.byType(TextField).at(2), 'secret1');
    await tester.enterText(find.byType(TextField).at(3), 'secret1');
    await tester.tap(find.text('Create account').first);
    await tester.pumpAndSettle();
    expect(fake.lastSignUpName, 'Mahad Akbar');
    expect(fake.lastSignUpEmail, 'a@b.com');
    expect(find.byType(CitizenShell), findsOneWidget);
  });

  testWidgets('sign-up email-in-use error is shown', (tester) async {
    final fake = FakeAuthService()
      ..signUpError = const AuthException(
        'An account already exists for this email. Try signing in instead.',
      );
    await tester.pumpWidget(wrap(SignUpScreen(authService: fake)));
    await tester.enterText(find.byType(TextField).at(0), 'Mahad Akbar');
    await tester.enterText(find.byType(TextField).at(1), 'a@b.com');
    await tester.enterText(find.byType(TextField).at(2), 'secret1');
    await tester.enterText(find.byType(TextField).at(3), 'secret1');
    await tester.tap(find.text('Create account').first);
    await tester.pumpAndSettle();
    expect(find.text('Could not create account'), findsOneWidget);
    expect(find.textContaining('already exists'), findsOneWidget);
  });

  testWidgets('password reset sends email and confirms', (tester) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(wrap(ResetPasswordScreen(authService: fake)));
    await tester.enterText(find.byType(TextField), 'a@b.com');
    await tester.tap(find.text('Send reset link'));
    await tester.pumpAndSettle();
    expect(fake.lastResetEmail, 'a@b.com');
    expect(find.text('Reset link sent'), findsOneWidget);
  });

  testWidgets('citizen sign-out returns to sign-in', (tester) async {
    final fake = FakeAuthService();
    const profile = AuthUserProfile(
      uid: 'uid-1',
      name: 'Mahad Akbar',
      email: 'a@b.com',
      role: UserRole.citizen,
    );
    await tester.pumpWidget(
      wrap(CitizenShell(authService: fake, profile: profile)),
    );
    await tester.tap(find.text('Account'));
    await tester.pumpAndSettle();
    expect(find.text('Mahad Akbar · Citizen'), findsOneWidget);
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(fake.signOutCalls, 1);
    expect(find.byType(SignInScreen), findsOneWidget);
  });

  testWidgets('employee sign-out returns to sign-in', (tester) async {
    final fake = FakeAuthService();
    const profile = AuthUserProfile(
      uid: 'uid-3',
      name: 'Field Emp',
      email: 'emp@b.com',
      role: UserRole.employee,
    );
    await tester.pumpWidget(
      wrap(EmployeeShell(authService: fake, profile: profile)),
    );
    await tester.tap(find.text('Account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(fake.signOutCalls, 1);
    expect(find.byType(SignInScreen), findsOneWidget);
  });

  group('S9 password UX helpers', () {
    test('confirm password must match exactly', () {
      expect(confirmPasswordError('secret1', 'secret1'), isNull);
      expect(
        confirmPasswordError('secret1', 'secret2'),
        contains('do not match'),
      );
      expect(confirmPasswordError('secret1', ''), contains('Re-enter'));
      // Passwords are never trimmed before comparison.
      expect(confirmPasswordError('secret1', 'secret1 '), isNotNull);
    });

    test('credential failures collapse to the generic message', () {
      expect(
        loginFailureMessageFor(
          'Incorrect email or password. Check your details and try again.',
        ),
        loginFailureMessage,
      );
      expect(
        loginFailureMessageFor(
          'No account found for this email. '
          'Check the email or create an account.',
        ),
        loginFailureMessage,
      );
      // Non-credential failures keep their actionable message.
      expect(
        loginFailureMessageFor(
          'Network error. Check your connection and try again.',
        ),
        contains('Network error'),
      );
    });
  });

  testWidgets('sign-up confirm-password mismatch blocks submit', (
    tester,
  ) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(wrap(SignUpScreen(authService: fake)));
    await tester.enterText(find.byType(TextField).at(0), 'Mahad Akbar');
    await tester.enterText(find.byType(TextField).at(1), 'a@b.com');
    await tester.enterText(find.byType(TextField).at(2), 'secret1');
    await tester.enterText(find.byType(TextField).at(3), 'secret2');
    await tester.tap(find.text('Create account').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Passwords do not match'), findsOneWidget);
    expect(fake.signUpCalls, 0);
    expect(find.byType(SignUpScreen), findsOneWidget);
  });

  group('S1 splash greeting', () {
    test('greeting depends on returning state', () {
      expect(splashGreeting(returningUser: false), 'Welcome');
      expect(splashGreeting(returningUser: true), 'Welcome back');
    });

    testWidgets('first-time splash welcomes and offers Get started', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const SplashScreen(returningUser: false)));
      await tester.pumpAndSettle();
      expect(find.text('Welcome'), findsOneWidget);
      expect(find.text('Welcome back'), findsNothing);
      expect(find.text('Get started'), findsOneWidget);
    });

    testWidgets('returning splash says Welcome back and Continue', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const SplashScreen(returningUser: true)));
      await tester.pumpAndSettle();
      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.text('Continue'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.byType(SignInScreen), findsOneWidget);
    });
  });

  testWidgets('splash restores signed-in employee by role', (tester) async {
    final fake = FakeAuthService(
      restoredProfile: const AuthUserProfile(
        uid: 'uid-3',
        name: 'Field Emp',
        email: 'emp@b.com',
        role: UserRole.employee,
      ),
    );
    await tester.pumpWidget(FixlyApp(authService: fake));
    expect(find.text('Get started'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pumpAndSettle();
    expect(find.byType(EmployeeShell), findsOneWidget);
  });

  testWidgets('splash stays when signed out', (tester) async {
    final fake = FakeAuthService();
    await tester.pumpWidget(FixlyApp(authService: fake));
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pumpAndSettle();
    expect(find.byType(SplashScreen), findsOneWidget);
    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(find.byType(SignInScreen), findsOneWidget);
  });
}
