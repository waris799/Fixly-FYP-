import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fixly/features/citizen/citizen_shell.dart';
import 'package:fixly/features/dashcam/dashcam_screens.dart';
import 'package:fixly/features/camera/photo_report.dart';
import 'package:fixly/features/states/state_screens.dart';
import 'package:fixly/core/theme.dart';

Widget wrap(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildFixlyTheme(),
  home: Scaffold(body: child),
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
  testWidgets('camera permission allows into location permission', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(const CameraPermissionScreen()));
    expect(find.textContaining('take pictures'), findsOneWidget);
    await tester.tap(find.text('While using the app'));
    await tester.pumpAndSettle();
    expect(find.textContaining("device's location"), findsOneWidget);
    await tester.tap(find.text('Only this time'));
    await tester.pumpAndSettle();
    expect(find.text('Dashcam preview'), findsWidgets);
  });

  testWidgets('denying permission reaches recovery screen', (tester) async {
    await tester.pumpWidget(wrap(const CameraPermissionScreen()));
    await tester.tap(find.text("Don't allow"));
    await tester.pumpAndSettle();
    expect(find.text('Access needed'), findsOneWidget);
    expect(find.text('Open Android settings'), findsOneWidget);
  });

  testWidgets('dashcam preview has no state chips or simulate action', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(const DashcamReadyScreen()));
    expect(find.text('Preview other states'), findsNothing);
    expect(find.text('Waiting for GPS'), findsNothing);
    expect(find.text('Simulate GPS fix'), findsNothing);
    expect(find.text('Start session (not yet available)'), findsOneWidget);
    await tester.pumpWidget(wrap(const DashcamWaitingGpsScreen()));
    expect(find.text('Simulate GPS fix'), findsNothing);
  });

  testWidgets('offline ready starts live offline session', (tester) async {
    await tester.pumpWidget(wrap(const DashcamOfflineReadyScreen()));
    await tester.tap(find.text('Start detection'));
    await tester.pumpAndSettle();
    expect(find.text('Detection not yet available'), findsOneWidget);
    expect(find.textContaining('nothing is being recorded'), findsOneWidget);
  });

  testWidgets('photo review reaches no-detection with manual option', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(const PhotoAiReviewScreen()));
    await tester.scrollUntilVisible(
      find.text('AI found nothing in this photo?'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.text('AI found nothing in this photo?'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI found nothing in this photo?'));
    await tester.pumpAndSettle();
    expect(find.text('No issue identified'), findsOneWidget);
    expect(find.text('Report manually instead'), findsOneWidget);
  });

  testWidgets('my reports shows empty state with no reports', (tester) async {
    var wentHome = false;
    await tester.pumpWidget(
      wrap(MyReportsScreen(reports: const [], onGoHome: () => wentHome = true)),
    );
    expect(find.text('No reports yet'), findsOneWidget);
    await tester.tap(find.text('Go to home'));
    expect(wentHome, isTrue);
  });

  testWidgets('my reports search with no match shows empty state', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(const MyReportsScreen()));
    await tester.enterText(find.byType(TextField), 'zzz-no-match');
    await tester.pumpAndSettle();
    expect(find.text('No matching reports'), findsOneWidget);
  });
}
