import 'dart:io';

import '../services/detection_service.dart';

/// How report evidence was captured on the device.
enum CaptureSource { camera, gallery, dashcam }

extension CaptureSourceX on CaptureSource {
  /// Value written to Firestore `reports/{id}.source`.
  ///
  /// Camera and gallery captures are both photo reports; dashcam
  /// captures keep their own source so routing/dedup can tell them
  /// apart later.
  String get firestoreValue =>
      this == CaptureSource.dashcam ? 'dashcam' : 'photo';
}

/// A photo/video captured or picked on the device, handed from the
/// camera page to the AI review screen.
///
/// The file stays on the device: the Firebase project is on the
/// Spark plan (no Storage), so reports store `photoUrl: null` plus a
/// SHA-256 [photoHash] of the evidence for later deduplication.
class CapturedImage {
  const CapturedImage(
    this.file,
    this.source, {
    this.category,
    this.detections = const [],
    this.detectionLatencyMs,
    this.detectionAvailable = false,
  });

  final File file;
  final CaptureSource source;

  /// Category suggested by on-device detection, when available.
  /// The citizen confirms or changes it on the review screen.
  final String? category;

  /// Real on-device detections for this capture (empty when the
  /// model found nothing or was unavailable — never simulated).
  final List<Detection> detections;

  /// Inference latency when detection ran, for device testing.
  final int? detectionLatencyMs;

  /// False when the model asset was missing/unloadable, so the
  /// review screen can say detection was unavailable instead of
  /// implying the AI looked and found nothing.
  final bool detectionAvailable;

  double? get detectionConfidence =>
      detections.isEmpty ? null : detections.first.confidence;
}
