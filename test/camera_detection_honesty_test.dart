import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Detection honesty guard: the live camera/dashcam path runs the
/// real on-device model (T-23) and must never fabricate detections.
/// Boxes come only from model results, an unavailable model clears
/// the overlay and says so, and no hard-coded label, confidence,
/// place or GPS text may appear in the live paths.
void main() {
  final cameraPage = File(
    'lib/features/camera/camera_page.dart',
  ).readAsStringSync();
  final dashcam = File(
    'lib/features/dashcam/dashcam_screens.dart',
  ).readAsStringSync();
  final capture = File('lib/models/capture.dart').readAsStringSync();
  final detection = File(
    'lib/services/detection_service.dart',
  ).readAsStringSync();

  test('no detection simulation or hard-coded boxes anywhere live', () {
    for (final source in [cameraPage, dashcam]) {
      expect(source, isNot(contains('_startDetectionSimulation')));
      expect(source, isNot(contains('Simulate')));
      expect(source, isNot(contains("label: 'Pothole'")));
      expect(source, isNot(contains('confidence: 0.')));
      expect(source, isNot(contains('Model Town')));
      expect(source, isNot(contains('GPS ±12')));
    }
  });

  test('camera boxes are built only from real model detections', () {
    expect(cameraPage, contains('DetectedObject.fromDetection'));
    expect(cameraPage, contains('DetectionService.shared'));
    expect(cameraPage, contains('detectCameraImage'));
    expect(cameraPage, contains('detectImageBytes'));
    // Unavailable inference clears stale boxes instead of keeping
    // them on screen as if current.
    expect(detection, contains('resolveLiveDetectionState'));
    expect(cameraPage, contains('AI model unavailable'));
  });

  test('capture carries real detections, empty when unavailable', () {
    expect(capture, contains('List<Detection> detections'));
    expect(capture, contains('detectionAvailable'));
    expect(detection, contains('DetectionResult.unavailable'));
  });
}
