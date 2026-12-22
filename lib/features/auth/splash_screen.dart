import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/department_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/report_service.dart';
import '../../widgets/fixly_widgets.dart';
import 'auth_screens.dart';

/// SharedPreferences flag recording that the splash has been shown
/// before, so a reopen can greet the user as returning (S1). It is
/// a UI-only marker: it holds no identity or session data.
const String splashSeenBeforeKey = 'fixly.splash.seenBefore.v1';

/// Eyebrow greeting shown above the Fixly wordmark on the splash.
String splashGreeting({required bool returningUser}) =>
    returningUser ? 'Welcome back' : 'Welcome';

/// Splash: dark green, logo, tagline, then sign-in.
///
/// The logo, greeting and artwork fade/slide in with a short
/// staggered entrance (skipped when the platform asks to reduce
/// motion). On a reopen — the seen-before flag is set, or a
/// persisted session is restored — the greeting reads
/// "Welcome back" instead of "Welcome".
///
/// When an [AuthService] is injected (the real app does this from
/// `main()`), a persisted session is restored after a brief splash
/// and routed by role. Without a service — widget/golden tests pump
/// it directly — it stays a static splash and never touches
/// Firebase or SharedPreferences; tests can pin the greeting with
/// [returningUser].
class SplashScreen extends StatefulWidget {
  const SplashScreen({
    super.key,
    this.authService,
    this.departmentService,
    this.reportService,
    this.locationService,
    this.localStore,
    this.returningUser,
  });

  final AuthService? authService;
  final DepartmentService? departmentService;
  final ReportService? reportService;
  final LocationService? locationService;
  final LocalStore? localStore;

  /// Overrides the seen-before lookup when set (tests/goldens).
  /// Null in the real app: the flag is read from SharedPreferences
  /// and a restored session also counts as returning.
  final bool? returningUser;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  bool _checkingSession = false;
  bool _returningUser = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _returningUser = widget.returningUser ?? false;
    if (widget.authService != null) {
      _checkingSession = true;
      if (widget.returningUser == null) {
        _resolveReturningUser();
      }
      _restoreSession();
    }
  }

  /// Reads the seen-before flag, then marks the splash as seen so
  /// the next reopen greets the user as returning. Any storage
  /// failure is ignored: the splash simply keeps the first-time
  /// greeting rather than blocking entry.
  Future<void> _resolveReturningUser() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final seenBefore = prefs.getBool(splashSeenBeforeKey) ?? false;
      if (seenBefore && mounted) {
        setState(() => _returningUser = true);
      }
      await prefs.setBool(splashSeenBeforeKey, true);
    } catch (_) {
      // Best-effort UI marker only; never block the splash on it.
    }
  }

  Future<void> _restoreSession() async {
    final auth = widget.authService!;
    // Brief splash before routing, even if the session check is fast.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    try {
      final profile = await auth.restoreSession();
      if (!mounted) return;
      if (profile != null) {
        // A restored session is a returning user by definition.
        setState(() => _returningUser = true);
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => homeForProfile(
              auth,
              profile,
              widget.reportService,
              departmentService: widget.departmentService,
              locationService: widget.locationService,
              localStore: widget.localStore,
            ),
          ),
        );
        return;
      }
      setState(() => _checkingSession = false);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _checkingSession = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _checkingSession = false;
        _error = 'Something went wrong. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: FixlyColors.dark,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Spacer(),
              const _SplashEntrance(
                begin: 0.0,
                child: FixlyLogo(size: 64, showWordmark: false),
              ),
              const SizedBox(height: 20),
              _SplashEntrance(
                begin: 0.15,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      splashGreeting(returningUser: _returningUser),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                        color: FixlyColors.lime,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Fixly',
                      style: TextStyle(
                        fontSize: 52,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'AI-powered civic issue detection, deduplication, and '
                      'routing for Punjab.',
                      style: TextStyle(fontSize: 17, color: Color(0xFFD1E2D6)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 32),
              const _SplashEntrance(
                begin: 0.35,
                child: RoadPlaceholder(height: 200),
              ),
              const Spacer(),
              if (_checkingSession) ...[
                const Center(
                  child: CircularProgressIndicator(color: FixlyColors.lime),
                ),
                const SizedBox(height: 16),
              ],
              _SplashEntrance(
                begin: 0.5,
                child: PrimaryButton(
                  label: _returningUser ? 'Continue' : 'Get started',
                  onPressed: _checkingSession
                      ? null
                      : () {
                          Navigator.of(context).pushReplacement(
                            MaterialPageRoute<void>(
                              builder: (_) => SignInScreen(
                                authService: widget.authService,
                                departmentService: widget.departmentService,
                                reportService: widget.reportService,
                                locationService: widget.locationService,
                                localStore: widget.localStore,
                              ),
                            ),
                          );
                        },
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFFFFD9A8),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One staggered piece of the splash entrance: fades in while
/// rising a few pixels, starting at [begin] of the shared 700 ms
/// timeline. Finite (no looping), and skipped entirely when the
/// platform requests reduced motion.
class _SplashEntrance extends StatelessWidget {
  const _SplashEntrance({required this.begin, required this.child});

  /// Fraction of the entrance timeline at which this piece starts.
  final double begin;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 700),
      curve: Interval(begin, 1, curve: Curves.easeOutCubic),
      builder: (context, value, child) => Opacity(
        opacity: value.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, (1 - value) * 18),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
