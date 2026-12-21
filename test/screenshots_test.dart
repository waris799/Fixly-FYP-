import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fixly/models/repair_task.dart';
import 'package:fixly/models/report.dart';
import 'package:fixly/core/theme.dart';
import 'package:fixly/features/auth/auth_screens.dart';
import 'package:fixly/features/auth/splash_screen.dart';
import 'package:fixly/features/citizen/citizen_shell.dart';
import 'package:fixly/features/dashcam/dashcam_screens.dart';
import 'package:fixly/features/employee/employee_shell.dart';
import 'package:fixly/features/camera/photo_report.dart';
import 'package:fixly/features/reports/report_details_screen.dart';
import 'package:fixly/features/states/state_screens.dart';

/// Portable golden-test fonts: Roboto + MaterialIcons ship inside every
/// Flutter SDK (`bin/cache/artifacts/material_fonts`), so locate them via
/// `FLUTTER_ROOT` or by walking up from the test runner executable instead
/// of hard-coding machine-specific absolute paths.
Directory flutterMaterialFontsDir() {
  const rel = 'bin/cache/artifacts/material_fonts';
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?) '$root/$rel',
  ];
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    candidates.add('${dir.path}/$rel');
    candidates.add('${dir.path}/material_fonts');
    dir = dir.parent;
  }
  for (final path in candidates) {
    if (File('$path/Roboto-Regular.ttf').existsSync()) {
      return Directory(path);
    }
  }
  throw StateError(
    'Flutter material_fonts not found; set FLUTTER_ROOT to your Flutter SDK. '
    'Searched: ${candidates.join(', ')}',
  );
}

Future<void> loadFont() async {
  final fonts = flutterMaterialFontsDir().path;
  Future<ByteData> bytes(String name) async =>
      ByteData.view(File('$fonts/$name').readAsBytesSync().buffer);
  final roboto = FontLoader('Roboto')
    ..addFont(bytes('Roboto-Regular.ttf'))
    ..addFont(bytes('Roboto-Bold.ttf'));
  await roboto.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(bytes('MaterialIcons-Regular.otf'));
  await icons.load();
}

Widget wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildFixlyTheme(),
  home: Scaffold(body: child),
);

void main() {
  setUpAll(loadFont);
  final screens = <String, Widget>{
    '01-splash': const SplashScreen(),
    '02-sign-in': const SignInScreen(),
    '03-citizen-home': const CitizenShell(),
    '04-dashcam-live': const DashcamLiveScreen(),
    '05-photo-ai-review': const PhotoAiReviewScreen(),
    '06-my-reports': const MyReportsScreen(),
    '07-report-details': ReportDetailsScreen(report: mockReports[1]),
    '08-employee-tasks': const EmployeeShell(),
    '09-task-details': TaskDetailsScreen(task: mockTasks.first),
    '10-camera-permission': const CameraPermissionScreen(),
    '11-location-permission': const LocationPermissionScreen(),
    '12-permission-recovery': const PermissionRecoveryScreen(),
    '13-waiting-gps': const DashcamWaitingGpsScreen(),
    '14-offline-ready': const DashcamOfflineReadyScreen(),
    '15-live-offline': const DashcamLiveOfflineScreen(),
    '16-dashcam-error': const DashcamErrorScreen(),
    '17-no-detection': const PhotoNoDetectionScreen(),
    '18-reports-empty': const MyReportsScreen(reports: []),
  };
  for (final entry in screens.entries) {
    testWidgets(entry.key, (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(wrap(entry.value));
      await tester.pump(const Duration(milliseconds: 300));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/${entry.key}.png'),
      );
    });
  }
}
