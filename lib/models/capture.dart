import 'dart:io';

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
  const CapturedImage(this.file, this.source, {this.category});

  final File file;
  final CaptureSource source;

  /// Category suggested by on-device detection, when available.
  /// Detection is not wired on this branch, so this stays null and
  /// the citizen selects the category on the review screen.
  final String? category;
}
