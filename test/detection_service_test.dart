import 'package:fixly/features/camera/camera_page.dart';
import 'package:fixly/services/detection_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a flattened [1, 7, candidates] YOLO output from rows of
/// [cx, cy, w, h, pothole, garbage, sewage].
List<double> channelMajor(List<List<double>> rows) {
  final candidates = rows.length;
  final out = List<double>.filled(7 * candidates, 0);
  for (var i = 0; i < candidates; i++) {
    for (var c = 0; c < 7; c++) {
      out[c * candidates + i] = rows[i][c];
    }
  }
  return out;
}

void main() {
  group('parseYoloOutput', () {
    test('per-class thresholds: pothole/garbage 0.35, sewage 0.70', () {
      final output = channelMajor([
        [0.5, 0.5, 0.4, 0.3, 0.90, 0.05, 0.02], // pothole
        [0.2, 0.2, 0.2, 0.2, 0.10, 0.80, 0.01], // garbage
        [0.8, 0.8, 0.3, 0.3, 0.01, 0.02, 0.75], // sewage above 0.70
        [0.1, 0.9, 0.2, 0.2, 0.35, 0.10, 0.10], // at pothole bar: dropped
        [0.9, 0.1, 0.2, 0.2, 0.20, 0.30, 0.59], // sewage FP range: dropped
      ]);
      final detections = parseYoloOutput(output, shape: [1, 7, 5]);
      expect(detections, hasLength(3));
      expect(detections.map((d) => d.category), [
        'Pothole',
        'Garbage',
        'Sewage leak',
      ]);
      expect(detections.first.confidence, closeTo(0.90, 1e-9));
      expect(detections.first.normalizedRect.left, closeTo(0.3, 1e-9));
      expect(detections.first.normalizedRect.top, closeTo(0.35, 1e-9));
      expect(detections.first.normalizedRect.right, closeTo(0.7, 1e-9));
      expect(detections.first.normalizedRect.bottom, closeTo(0.65, 1e-9));
    });

    test('accepts transposed [1, candidates, 7] output', () {
      final rows = [
        [0.5, 0.5, 0.4, 0.4, 0.05, 0.05, 0.88],
      ]; // sewage clears 0.70
      final flat = rows.expand((r) => r).toList();
      final detections = parseYoloOutput(flat, shape: [1, 1, 7]);
      expect(detections, hasLength(1));
      expect(detections.single.label, 'sewage');
    });

    test('sewage below its bar falls back to passing pothole', () {
      final output = channelMajor([
        [0.5, 0.5, 0.4, 0.4, 0.40, 0.02, 0.59],
      ]);
      final detections = parseYoloOutput(output, shape: [1, 7, 1]);
      expect(detections.single.label, 'pothole');
    });

    test('rejects unexpected shapes', () {
      expect(
        () => parseYoloOutput([0, 0, 0], shape: [1, 3, 1]),
        throwsArgumentError,
      );
    });

    test('letterbox maps boxes back to source coordinates', () {
      // 1280x720 source into 640: scale 0.5, padY 140.
      final letterbox = Letterbox.fit(1280, 720, 640);
      final output = channelMajor([
        // Centered box in letterboxed space.
        [0.5, 0.5, 0.5, 0.28125, 0.9, 0.0, 0.0],
      ]);
      final detections = parseYoloOutput(
        output,
        shape: [1, 7, 1],
        letterbox: letterbox,
      );
      final rect = detections.single.normalizedRect;
      expect(rect.left, closeTo(0.25, 1e-6));
      expect(rect.right, closeTo(0.75, 1e-6));
      expect(rect.top, closeTo(0.25, 1e-6));
      expect(rect.bottom, closeTo(0.75, 1e-6));
    });
  });

  group('nonMaxSuppression', () {
    Detection det(int cls, double conf, Rect rect) => Detection(
      classIndex: cls,
      label: detectionLabels[cls],
      category: detectionCategories[cls],
      confidence: conf,
      normalizedRect: rect,
    );

    test('class-agnostic: one label per overlapping object', () {
      final kept = nonMaxSuppression([
        det(0, 0.90, const Rect.fromLTWH(0.2, 0.2, 0.4, 0.4)),
        det(0, 0.80, const Rect.fromLTWH(0.22, 0.22, 0.4, 0.4)),
        det(2, 0.85, const Rect.fromLTWH(0.2, 0.2, 0.4, 0.4)),
        det(0, 0.70, const Rect.fromLTWH(0.7, 0.7, 0.2, 0.2)),
      ]);
      expect(kept, hasLength(2));
      expect(kept.map((d) => d.confidence), [0.90, 0.70]);
    });

    test('rectIou basics', () {
      const a = Rect.fromLTWH(0, 0, 0.5, 0.5);
      expect(rectIou(a, a), closeTo(1, 1e-9));
      expect(rectIou(a, const Rect.fromLTWH(0.5, 0.5, 0.5, 0.5)), 0);
    });
  });

  group('resolveLiveDetectionState', () {
    DetectedObject overlay(Detection detection) => DetectedObject(
      label: detection.category,
      confidence: detection.confidence,
      normalizedRect: detection.normalizedRect,
      color: Colors.lime,
    );

    test('unavailable inference clears previous overlay boxes', () async {
      final previous = await resolveLiveDetectionState(
        Future.value(
          const DetectionResult(
            detections: [
              Detection(
                classIndex: 0,
                label: 'pothole',
                category: 'Pothole',
                confidence: 0.9,
                normalizedRect: Rect.fromLTWH(0.2, 0.2, 0.4, 0.4),
              ),
            ],
            latencyMs: 42,
            available: true,
          ),
        ),
        overlay,
      );
      expect(previous.objects, hasLength(1));

      final unavailable = await resolveLiveDetectionState(
        Future.value(const DetectionResult.unavailable('model missing')),
        overlay,
      );
      expect(unavailable.available, isFalse);
      expect(unavailable.latencyMs, isNull);
      expect(unavailable.objects, isEmpty);
    });

    test('thrown inference failure clears overlay boxes', () async {
      final failed = await resolveLiveDetectionState(
        Future<DetectionResult>.error(StateError('inference failed')),
        overlay,
      );
      expect(failed.available, isFalse);
      expect(failed.latencyMs, isNull);
      expect(failed.objects, isEmpty);
    });
  });
}
