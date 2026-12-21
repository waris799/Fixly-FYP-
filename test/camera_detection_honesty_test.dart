import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// T-22 guard: the live camera/dashcam path must not fabricate
/// detections. Until the on-device model (apk-tflite-build branch)
/// is wired with its asset and dependencies, the camera page shows
/// an honest "detection not yet available" state and produces no
/// boxes, labels, GPS text or suggested category.
void main() {
  final cameraPage = File(
    'lib/features/camera/camera_page.dart',
  ).readAsStringSync();
  final capture = File('lib/models/capture.dart').readAsStringSync();

  test('camera page has no detection simulation or fake boxes', () {
    expect(cameraPage, isNot(contains('_startDetectionSimulation')));
    expect(cameraPage, isNot(contains('DetectedObject')));
    expect(cameraPage, isNot(contains('ObjectDetectionPainter')));
    expect(cameraPage, isNot(contains('Auto Detection')));
    // No hard-coded detection label/confidence in the live path.
    expect(cameraPage, isNot(contains("label: 'Pothole'")));
    expect(cameraPage, isNot(contains('confidence: 0.')));
  });

  test('camera page states detection is not yet available', () {
    expect(cameraPage, contains('Detection not yet available'));
    expect(
      cameraPage,
      contains('automatic detection is not'),
    );
  });

  test('no fabricated place/GPS label in live camera paths', () {
    for (final path in [
      'lib/features/camera/camera_page.dart',
      'lib/features/dashcam/dashcam_screens.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source, isNot(contains('Model Town')), reason: path);
      expect(source, isNot(contains('GPS ±')), reason: path);
    }
  });

  test('capture category stays unset until real detection is wired', () {
    expect(capture, contains('Detection is not wired'));
    expect(cameraPage, isNot(contains('category:')));
  });
}
