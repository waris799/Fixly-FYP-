import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../features/auth/splash_screen.dart';
import '../services/auth_service.dart';
import '../services/department_service.dart';
import '../services/local_store.dart';
import '../services/location_service.dart';
import '../services/report_service.dart';

/// Root widget. Services are injected from `main()` in the real
/// app; tests pump [FixlyApp] without them (or with fakes) so they
/// never initialize or call Firebase.
class FixlyApp extends StatelessWidget {
  const FixlyApp({
    super.key,
    this.authService,
    this.departmentService,
    this.reportService,
    this.locationService,
    this.localStore,
  });

  /// When set, the splash restores any persisted session and routes
  /// by role; when null (tests) the splash is static.
  final AuthService? authService;
  final DepartmentService? departmentService;
  final ReportService? reportService;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Fixly',
      debugShowCheckedModeBanner: false,
      theme: buildFixlyTheme(),
      home: SplashScreen(
        authService: authService,
        departmentService: departmentService,
        reportService: reportService,
        locationService: locationService,
        localStore: localStore,
      ),
    );
  }
}
