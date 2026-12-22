import 'package:flutter/material.dart';

import '../../services/auth_service.dart';
import '../../services/department_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/report_service.dart';
import '../../widgets/fixly_widgets.dart';
import '../citizen/citizen_shell.dart';
import '../employee/employee_shell.dart';
import '../department/department_shell.dart';

export '../../services/auth_service.dart' show UserRole;

bool _looksLikeEmail(String value) =>
    RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value.trim());

/// Generic, actionable message for a failed email/password login
/// (S9). It never reveals whether the email or the password was
/// the problem, and credentials are never logged.
const String loginFailureMessage =
    'Sign-in failed. Check your email and password, then try again.';

/// Maps a service sign-in failure to what the user sees. Credential
/// failures collapse to [loginFailureMessage] so the UI cannot be
/// used to probe which accounts exist; non-credential failures
/// (network, role tab, disabled account) keep their actionable
/// service message.
String loginFailureMessageFor(String serviceMessage) {
  final credentialFailure =
      serviceMessage.startsWith('Incorrect email or password') ||
      serviceMessage.startsWith('No account found');
  return credentialFailure ? loginFailureMessage : serviceMessage;
}

/// Confirm-password validation for registration (S9): null when
/// [confirmPassword] matches [password], otherwise the error to
/// show. Comparison is exact — passwords are never trimmed.
String? confirmPasswordError(String password, String confirmPassword) {
  if (confirmPassword.isEmpty) {
    return 'Re-enter your password to confirm it.';
  }
  if (confirmPassword != password) {
    return 'Passwords do not match. Re-enter both passwords.';
  }
  return null;
}

/// Shell for a signed-in [profile], routed by its Firestore role.
Widget homeForProfile(
  AuthService auth,
  AuthUserProfile profile,
  ReportService? reportService, {
  LocationService? locationService,
  LocalStore? localStore,
  DepartmentService? departmentService,
}) => switch (profile.role) {
  UserRole.citizen => CitizenShell(
        authService: auth,
        profile: profile,
        reportService: reportService,
        locationService: locationService,
        localStore: localStore,
      ),
  UserRole.employee => EmployeeShell(
        authService: auth,
        profile: profile,
        reportService: reportService,
        locationService: locationService,
        localStore: localStore,
      ),
  UserRole.officer => DepartmentShell(
    authService: auth,
    profile: profile,
    departmentService: departmentService,
    reportService: reportService,
    locationService: locationService,
    localStore: localStore,
  ),
};

class SignInScreen extends StatefulWidget {
  const SignInScreen({
    super.key,
    this.authService,
    this.departmentService,
    this.reportService,
    this.locationService,
    this.localStore,
  });

  final AuthService? authService;
  final DepartmentService? departmentService;
  final ReportService? reportService;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  // Lazily resolves Firebase singletons only when an action runs, so
  // pumping this screen in tests does not touch Firebase.
  late final AuthService _auth = widget.authService ?? FirebaseAuthService();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  UserRole _role = UserRole.citizen;
  bool _busy = false;
  bool _showPassword = false;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (!_looksLikeEmail(email)) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = 'Enter your password.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final profile = await _auth.signIn(
        email: email,
        password: password,
        requiredRole: _role,
      );
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => homeForProfile(
            _auth,
            profile,
            widget.reportService,
            departmentService: widget.departmentService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ),
      );
    } on AuthException catch (e) {
      // S9: a failed email/password login clears BOTH fields so
      // neither credential lingers on screen, and shows a generic
      // actionable error. Credentials are never logged.
      if (mounted) {
        setState(() {
          _emailController.clear();
          _passwordController.clear();
          _error = loginFailureMessageFor(e.message);
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _emailController.clear();
          _passwordController.clear();
          _error = loginFailureMessage;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Citizen Google sign-in. A null profile means the user
  /// cancelled the account picker: stay on sign-in, no error.
  Future<void> _signInWithGoogle() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final profile = await _auth.signInWithGoogle();
      if (!mounted || profile == null) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => homeForProfile(
            _auth,
            profile,
            widget.reportService,
            departmentService: widget.departmentService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ),
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const FixlyLogo(),
            const SizedBox(height: 36),
            const SectionHeader(
              title: 'Welcome back',
              subtitle: 'Sign in to report and track civic issues.',
            ),
            const SizedBox(height: 24),
            FixlyTabs(
              labels: const ['Citizen', 'Employee'],
              selected: _role == UserRole.citizen ? 'Citizen' : 'Employee',
              onChanged: (label) {
                if (_busy) return;
                setState(() {
                  _role = label == 'Citizen'
                      ? UserRole.citizen
                      : UserRole.employee;
                  _error = null;
                });
              },
            ),
            if (_role != UserRole.citizen) ...[
              const SizedBox(height: 12),
              FixlyTabs(
                labels: const ['Field employee', 'Department officer'],
                selected: _role == UserRole.officer ? 'Department officer' : 'Field employee',
                onChanged: (label) {
                  if (_busy) return;
                  setState(() {
                    _role = label == 'Department officer' ? UserRole.officer : UserRole.employee;
                    _error = null;
                  });
                },
              ),
            ],
            const SizedBox(height: 24),
            TextField(
              controller: _emailController,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              textInputAction: TextInputAction.next,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: switch (_role) {
                  UserRole.citizen => 'Email',
                  UserRole.employee => 'Employee email',
                  UserRole.officer => 'Officer email',
                },
                prefixIcon: const Icon(Icons.mail_outline),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _passwordController,
              enabled: !_busy,
              obscureText: !_showPassword,
              autofillHints: const [AutofillHints.password],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                if (!_busy) _signIn();
              },
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: 'Password',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  tooltip: _showPassword ? 'Hide password' : 'Show password',
                  icon: Icon(
                    _showPassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _showPassword = !_showPassword),
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                ResetPasswordScreen(authService: _auth),
                          ),
                        );
                      },
                child: const Text('Forgot password?'),
              ),
            ),
            if (_error != null) ...[
              InfoBanner(
                title: 'Could not sign in',
                body: _error!,
                icon: Icons.error_outline,
                warning: true,
              ),
              const SizedBox(height: 16),
            ],
            const SizedBox(height: 8),
            PrimaryButton(
              label: _busy ? 'Signing in…' : 'Sign in',
              loading: _busy,
              onPressed: _busy ? null : _signIn,
            ),
            if (_role == UserRole.citizen) ...[
              const SizedBox(height: 16),
              SecondaryButton(
                label: 'Continue with Google',
                onPressed: _busy ? null : _signInWithGoogle,
              ),
              const SizedBox(height: 16),
              SecondaryButton(
                label: 'Create account',
                onPressed: _busy
                    ? null
                    : () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => SignUpScreen(
                              authService: _auth,
                              reportService: widget.reportService,
                              locationService: widget.locationService,
                              localStore: widget.localStore,
                            ),
                          ),
                        );
                      },
              ),
            ] else
              const InfoBanner(
                title: 'Staff accounts are created by your administrator',
                body:
                    'Staff accounts are created by your department '
                    'administrator. Contact your department office if you '
                    "don't have login details.",
                icon: Icons.admin_panel_settings_outlined,
              ),
          ],
        ),
      ),
    );
  }
}

/// Citizen-only sign-up. Employee accounts are created by the department
/// administrator, so there is no employee sign-up path in the app.
class SignUpScreen extends StatefulWidget {
  const SignUpScreen({
    super.key,
    this.authService,
    this.reportService,
    this.locationService,
    this.localStore,
  });

  final AuthService? authService;
  final ReportService? reportService;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  State<SignUpScreen> createState() => _SignUpScreenState();
}

class _SignUpScreenState extends State<SignUpScreen> {
  late final AuthService _auth = widget.authService ?? FirebaseAuthService();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _busy = false;
  bool _showPassword = false;
  bool _showConfirmPassword = false;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _signUp() async {
    final name = _nameController.text.trim();
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (name.isEmpty) {
      setState(() => _error = 'Enter your full name.');
      return;
    }
    if (!_looksLikeEmail(email)) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    if (password.length < 6) {
      setState(
        () => _error = 'That password is too weak. Use at least 6 characters.',
      );
      return;
    }
    // S9: confirm-password must match before the service is called.
    final confirmError = confirmPasswordError(
      password,
      _confirmPasswordController.text,
    );
    if (confirmError != null) {
      setState(() => _error = confirmError);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final profile = await _auth.signUpCitizen(
        name: name,
        email: email,
        password: password,
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => homeForProfile(
            _auth,
            profile,
            widget.reportService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ),
        (route) => false,
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Create account')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SectionHeader(
              title: 'Citizen sign-up',
              subtitle: 'Report potholes and track repairs in your city.',
            ),
            const SizedBox(height: 28),
            TextField(
              controller: _nameController,
              enabled: !_busy,
              autofillHints: const [AutofillHints.name],
              textInputAction: TextInputAction.next,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: const InputDecoration(
                labelText: 'Full name',
                prefixIcon: Icon(Icons.person_outline),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _emailController,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              textInputAction: TextInputAction.next,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: const InputDecoration(
                labelText: 'Email',
                prefixIcon: Icon(Icons.mail_outline),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _passwordController,
              enabled: !_busy,
              obscureText: !_showPassword,
              autofillHints: const [AutofillHints.newPassword],
              textInputAction: TextInputAction.next,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: 'Password',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  tooltip: _showPassword ? 'Hide password' : 'Show password',
                  icon: Icon(
                    _showPassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _showPassword = !_showPassword),
                ),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _confirmPasswordController,
              enabled: !_busy,
              obscureText: !_showConfirmPassword,
              autofillHints: const [AutofillHints.newPassword],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                if (!_busy) _signUp();
              },
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: InputDecoration(
                labelText: 'Confirm password',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  tooltip: _showConfirmPassword
                      ? 'Hide confirm password'
                      : 'Show confirm password',
                  icon: Icon(
                    _showConfirmPassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: () => setState(
                    () => _showConfirmPassword = !_showConfirmPassword,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 28),
            if (_error != null) ...[
              InfoBanner(
                title: 'Could not create account',
                body: _error!,
                icon: Icons.error_outline,
                warning: true,
              ),
              const SizedBox(height: 16),
            ],
            PrimaryButton(
              label: _busy ? 'Creating account…' : 'Create account',
              loading: _busy,
              onPressed: _busy ? null : _signUp,
            ),
          ],
        ),
      ),
    );
  }
}

class ResetPasswordScreen extends StatefulWidget {
  const ResetPasswordScreen({super.key, this.authService});

  final AuthService? authService;

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  late final AuthService _auth = widget.authService ?? FirebaseAuthService();
  final _emailController = TextEditingController();
  bool _busy = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _sendReset() async {
    final email = _emailController.text.trim();
    if (!_looksLikeEmail(email)) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _auth.sendPasswordResetEmail(email);
      if (mounted) setState(() => _sent = true);
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Reset password')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SectionHeader(
              title: 'Forgot your password?',
              subtitle: 'Enter your email and we will send a reset link.',
            ),
            const SizedBox(height: 28),
            TextField(
              controller: _emailController,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                if (!_busy) _sendReset();
              },
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              decoration: const InputDecoration(
                labelText: 'Email',
                prefixIcon: Icon(Icons.mail_outline),
              ),
            ),
            const SizedBox(height: 24),
            if (_sent) ...[
              const InfoBanner(
                title: 'Reset link sent',
                body:
                    'Check your inbox and follow the link to choose a '
                    'new password.',
                icon: Icons.mark_email_read_outlined,
              ),
              const SizedBox(height: 24),
            ],
            if (_error != null) ...[
              InfoBanner(
                title: 'Could not send reset link',
                body: _error!,
                icon: Icons.error_outline,
                warning: true,
              ),
              const SizedBox(height: 24),
            ],
            PrimaryButton(
              label: _busy
                  ? 'Sending…'
                  : _sent
                  ? 'Send again'
                  : 'Send reset link',
              loading: _busy,
              onPressed: _busy ? null : _sendReset,
            ),
          ],
        ),
      ),
    );
  }
}
