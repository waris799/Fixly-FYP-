import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/department_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/report_service.dart';
import '../../widgets/fixly_widgets.dart';
import 'auth_screens.dart';

/// Splash: dark green, logo, tagline, then sign-in.
///
/// When an [AuthService] is injected (the real app does this from
/// `main()`), a persisted session is restored after a brief splash
/// and routed by role. Without a service — widget/golden tests pump
/// it directly — it stays a static splash and never touches Firebase.
class SplashScreen extends StatefulWidget {
  const SplashScreen({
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
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  bool _checkingSession = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.authService != null) {
      _checkingSession = true;
      _restoreSession();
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
              const FixlyLogo(size: 64, showWordmark: false),
              const SizedBox(height: 20),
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
              const SizedBox(height: 32),
              const RoadPlaceholder(height: 200),
              const Spacer(),
              if (_checkingSession) ...[
                const Center(
                  child: CircularProgressIndicator(color: FixlyColors.lime),
                ),
                const SizedBox(height: 16),
              ],
              PrimaryButton(
                label: 'Get started',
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
