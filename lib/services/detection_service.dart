import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:camera/camera.dart' show CameraImage;
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

/// On-device YOLOv8 detection for Fixly (merged 3-class model).
///
/// Model asset: `assets/models/fixly_merged.tflite`
/// Classes: 0 pothole, 1 garbage, 2 sewage.
/// Input: float32 NCHW [1, 3, 640, 640] channel-planar (verified
/// against artifact sha256 196d73eb…b284), pixels normalized 0..1.
/// Output: [1, 7, 8400] (cx, cy, w, h + 3 class scores, normalized
/// coordinates). A transposed [1, 8400, 7] output is also accepted.
///
/// Nothing here fabricates detections: when the model asset is
/// missing or fails to load, [detectImageBytes]/[detectCameraImage]
/// return a [DetectionResult] with [DetectionResult.available] false
/// and an empty detection list, so the UI can say so honestly and
/// fall back to manual category selection.
class Detection {
  const Detection({
    required this.classIndex,
    required this.label,
    required this.category,
    required this.confidence,
    required this.normalizedRect,
  });

  final int classIndex;

  /// Short model label, e.g. `pothole`.
  final String label;

  /// Report category the label maps to, e.g. `Sewage leak`.
  final String category;

  final double confidence;

  /// Box in 0..1 coordinates relative to the source image.
  final Rect normalizedRect;

  @override
  String toString() =>
      'Detection($label ${(confidence * 100).toStringAsFixed(1)}% '
      '$normalizedRect)';
}

class DetectionResult {
  const DetectionResult({
    required this.detections,
    required this.latencyMs,
    required this.available,
    this.error,
  });

  const DetectionResult.unavailable(this.error)
    : detections = const [],
      latencyMs = 0,
      available = false;

  final List<Detection> detections;

  /// Preprocess + inference + postprocess wall time.
  final int latencyMs;

  /// False when the model asset is missing/unloadable.
  final bool available;
  final String? error;

  Detection? get best => detections.isEmpty ? null : detections.first;
}

/// One live-frame inference plus, when something was detected, a
/// JPEG of that exact frame to retain as report evidence. The
/// evidence is encoded from the same pixels the model saw, so a
/// dashcam capture can never pair a detection with a different
/// moment. [jpegBytes] is null when nothing was detected (no
/// encoding cost on empty frames) or detection was unavailable.
class FrameDetection {
  const FrameDetection({required this.result, this.jpegBytes});

  final DetectionResult result;
  final Uint8List? jpegBytes;
}

/// Resolves one live-inference attempt into overlay state.
///
/// An unavailable result or a thrown inference failure always clears
/// the overlay: boxes from an earlier frame must never remain visible
/// as though they were current detections.
Future<({bool available, int? latencyMs, List<T> objects})>
resolveLiveDetectionState<T>(
  Future<DetectionResult> inference,
  T Function(Detection detection) toOverlay,
) async {
  try {
    final result = await inference;
    if (!result.available) {
      return (available: false, latencyMs: null, objects: <T>[]);
    }
    return (
      available: true,
      latencyMs: result.latencyMs,
      objects: result.detections.map(toOverlay).toList(),
    );
  } catch (_) {
    return (available: false, latencyMs: null, objects: <T>[]);
  }
}

const List<String> detectionLabels = ['pothole', 'garbage', 'sewage'];
const List<String> detectionCategories = ['Pothole', 'Garbage', 'Sewage leak'];

/// Per-class confidence thresholds, tuned from iQOO field evidence
/// (2026-12-21): sewage false-positived on a manhole at 59% and on
/// plain road at 75% is only partly fixable by threshold, while
/// pothole/garbage were missed, so their bar is lowered and sewage
/// raised. A candidate is labelled by its highest-scoring class
/// that clears that class's own threshold, so a 0.59 sewage /
/// 0.40 pothole box surfaces as pothole instead of vanishing.
const List<double> detectionThresholds = [0.35, 0.35, 0.70];

/// Parses raw YOLOv8 output into detections.
///
/// [output] is the flattened tensor. Expected shape [1, 7, 8400]
/// (channel-major: 7 rows of 8400), but [1, 8400, 7] is detected
/// from [shape] and handled too. Coordinates are normalized
/// cx/cy/w/h relative to the letterboxed 640 input; [letterbox]
/// maps them back to source-image coordinates. Boxes whose best
/// class clears no per-class threshold in [thresholds] are dropped
/// and class-agnostic non-maximum suppression removes duplicates
/// (any class) with IoU above [iouThreshold].
List<Detection> parseYoloOutput(
  List<double> output, {
  required List<int> shape,
  List<double> thresholds = detectionThresholds,
  double iouThreshold = 0.45,
  Letterbox? letterbox,
}) {
  final channels = 4 + detectionLabels.length; // 7
  final int candidates;
  final bool channelMajor;
  if (shape.length == 3 && shape[1] == channels) {
    candidates = shape[2];
    channelMajor = true;
  } else if (shape.length == 3 && shape[2] == channels) {
    candidates = shape[1];
    channelMajor = false;
  } else {
    throw ArgumentError('Unexpected YOLO output shape: $shape');
  }
  if (output.length < channels * candidates) {
    throw ArgumentError(
      'YOLO output too small: ${output.length} < ${channels * candidates}',
    );
  }

  double value(int channel, int index) => channelMajor
      ? output[channel * candidates + index]
      : output[index * channels + channel];

  final raw = <Detection>[];
  for (var i = 0; i < candidates; i++) {
    var bestClass = -1;
    var bestScore = 0.0;
    for (var c = 0; c < detectionLabels.length; c++) {
      final score = value(4 + c, i);
      if (score > thresholds[c] && score > bestScore) {
        bestScore = score;
        bestClass = c;
      }
    }
    if (bestClass < 0) continue;

    final cx = value(0, i);
    final cy = value(1, i);
    final w = value(2, i);
    final h = value(3, i);
    if (w <= 0 || h <= 0) continue;

    var rect = Rect.fromLTRB(cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2);
    if (letterbox != null) rect = letterbox.toSource(rect);
    rect = Rect.fromLTRB(
      rect.left.clamp(0.0, 1.0),
      rect.top.clamp(0.0, 1.0),
      rect.right.clamp(0.0, 1.0),
      rect.bottom.clamp(0.0, 1.0),
    );
    if (rect.width <= 0 || rect.height <= 0) continue;

    raw.add(
      Detection(
        classIndex: bestClass,
        label: detectionLabels[bestClass],
        category: detectionCategories[bestClass],
        confidence: bestScore.clamp(0.0, 1.0),
        normalizedRect: rect,
      ),
    );
  }
  return nonMaxSuppression(raw, iouThreshold: iouThreshold);
}

/// Greedy class-agnostic NMS, highest confidence first: one box
/// per physical object, so a hole cannot carry pothole and sewage
/// labels at once.
List<Detection> nonMaxSuppression(
  List<Detection> detections, {
  double iouThreshold = 0.45,
}) {
  final sorted = [...detections]
    ..sort((a, b) => b.confidence.compareTo(a.confidence));
  final kept = <Detection>[];
  for (final candidate in sorted) {
    final suppressed = kept.any(
      (k) => rectIou(k.normalizedRect, candidate.normalizedRect) > iouThreshold,
    );
    if (!suppressed) kept.add(candidate);
  }
  return kept;
}

double rectIou(Rect a, Rect b) {
  final left = math.max(a.left, b.left);
  final top = math.max(a.top, b.top);
  final right = math.min(a.right, b.right);
  final bottom = math.min(a.bottom, b.bottom);
  final intersection =
      math.max(0.0, right - left) * math.max(0.0, bottom - top);
  if (intersection <= 0) return 0;
  final union = a.width * a.height + b.width * b.height - intersection;
  return union <= 0 ? 0 : intersection / union;
}

/// Letterbox geometry: source image scaled to fit [size]x[size]
/// with grey padding, and the inverse mapping for boxes.
class Letterbox {
  const Letterbox({
    required this.scale,
    required this.padX,
    required this.padY,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.size,
  });

  factory Letterbox.fit(int sourceWidth, int sourceHeight, int size) {
    final scale = math.min(size / sourceWidth, size / sourceHeight);
    final resizedW = (sourceWidth * scale).round();
    final resizedH = (sourceHeight * scale).round();
    return Letterbox(
      scale: scale,
      padX: (size - resizedW) / 2,
      padY: (size - resizedH) / 2,
      sourceWidth: sourceWidth,
      sourceHeight: sourceHeight,
      size: size,
    );
  }

  final double scale;
  final double padX;
  final double padY;
  final int sourceWidth;
  final int sourceHeight;
  final int size;

  /// Maps a normalized rect in letterboxed input space back to
  /// normalized source-image space.
  Rect toSource(Rect r) {
    double x(double v) => (v * size - padX) / scale / sourceWidth;
    double y(double v) => (v * size - padY) / scale / sourceHeight;
    return Rect.fromLTRB(x(r.left), y(r.top), x(r.right), y(r.bottom));
  }
}

class DetectionService {
  DetectionService({this.modelAsset = 'assets/models/fixly_merged.tflite'});

  /// Process-wide shared instance so the interpreter is loaded once
  /// and reused across camera/photo/gallery flows.
  static final DetectionService shared = DetectionService();

  bool _inFlight = false;

  final String modelAsset;
  static const int inputSize = 640;

  Interpreter? _interpreter;
  Delegate? _delegate;
  Future<bool>? _loading;
  String? _loadError;
  String _backend = 'unavailable';

  bool get isLoaded => _interpreter != null;
  String? get loadError => _loadError;

  /// Backend actually in use: gpu / nnapi / xnnpack / cpu.
  String get backend => _backend;

  /// Loads the interpreter once. Returns false (with [loadError]
  /// set) when the asset is missing or invalid — callers must not
  /// present fallback boxes as detections.
  Future<bool> ensureLoaded() {
    if (_interpreter != null) return Future.value(true);
    return _loading ??= _load();
  }

  Future<bool> _load() async {
    try {
      await rootBundle.load(modelAsset);
    } catch (e) {
      _loadError = 'Detection model unavailable: $e';
      _loading = null;
      return false;
    }
    // GPU first (any phone GPU), then NNAPI/XNNPack, then CPU.
    // Each attempt is warmup-validated: a delegate that loads but
    // fails to run falls through instead of breaking detection.
    final attempts =
        <(String, InterpreterOptions Function(), Delegate? Function())>[
          if (Platform.isAndroid)
            (
              'gpu',
              () => InterpreterOptions()..threads = 4,
              () => GpuDelegateV2(
                options: GpuDelegateOptionsV2(isPrecisionLossAllowed: true),
              ),
            ),
          if (Platform.isIOS)
            (
              'gpu',
              () => InterpreterOptions()..threads = 4,
              () => GpuDelegate(
                options: GpuDelegateOptions(allowPrecisionLoss: true),
              ),
            ),
          if (Platform.isAndroid)
            (
              'nnapi',
              () => InterpreterOptions()
                ..threads = 4
                ..useNnApiForAndroid = true,
              () => null,
            ),
          (
            'xnnpack',
            () => InterpreterOptions()..threads = 4,
            () =>
                XNNPackDelegate(options: XNNPackDelegateOptions(numThreads: 4)),
          ),
          ('cpu', () => InterpreterOptions()..threads = 4, () => null),
        ];
    Object? lastError;
    for (final (name, makeOptions, makeDelegate) in attempts) {
      Delegate? delegate;
      Interpreter? interpreter;
      try {
        delegate = makeDelegate();
        final options = makeOptions();
        if (delegate != null) options.addDelegate(delegate);
        interpreter = await Interpreter.fromAsset(modelAsset, options: options);
        final inputShape = interpreter.getInputTensor(0).shape;
        if (inputShape.toString() != '[1, 3, 640, 640]') {
          throw StateError('Unexpected model input shape: $inputShape');
        }
        // Warmup: zero frame must run and produce finite output.
        final outputShape = interpreter.getOutputTensor(0).shape;
        final output = Float32List(outputShape.reduce((a, b) => a * b));
        interpreter.run(
          Float32List(3 * inputSize * inputSize).buffer,
          output.buffer,
        );
        if (!output.any((v) => v.isFinite && v != 0)) {
          throw StateError('Warmup produced no finite output');
        }
        _interpreter = interpreter;
        _delegate = delegate;
        _backend = name;
        _loadError = null;
        _loading = null;
        return true;
      } catch (e) {
        lastError = e;
        interpreter?.close();
        try {
          delegate?.delete();
        } catch (_) {}
      }
    }
    _interpreter = null;
    _backend = 'unavailable';
    _loadError = 'Detection model unavailable: $lastError';
    _loading = null;
    return false;
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;
    try {
      _delegate?.delete();
    } catch (_) {}
    _delegate = null;
    _backend = 'unavailable';
  }

  /// Runs detection on encoded photo bytes (JPEG/PNG from camera or
  /// gallery). EXIF orientation is baked in before inference.
  Future<DetectionResult> detectImageBytes(Uint8List bytes) async {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return const DetectionResult.unavailable(
        'Could not decode the captured photo.',
      );
    }
    return _detect(img.bakeOrientation(decoded));
  }

  img.Image? _frameToRgb(CameraImage frame, int sensorOrientation) {
    var rgb = _cameraImageToRgb(frame);
    if (rgb != null && sensorOrientation % 360 != 0) {
      // Sensor frames arrive in sensor orientation (typically
      // landscape); rotate to match the portrait preview so boxes
      // align. Rear camera only — no mirroring applied.
      rgb = img.copyRotate(rgb, angle: sensorOrientation);
    }
    return rgb;
  }

  /// Runs detection on a live camera frame (YUV420 on Android,
  /// BGRA8888 on iOS). Callers throttle: one inference at a time.
  Future<DetectionResult> detectCameraImage(
    CameraImage frame, {
    int sensorOrientation = 0,
  }) async {
    final rgb = _frameToRgb(frame, sensorOrientation);
    if (rgb == null) {
      return DetectionResult.unavailable(
        'Unsupported camera frame format: ${frame.format.group}',
      );
    }
    return _detect(rgb);
  }

  /// Live-frame detection for the dashcam session: same inference
  /// as [detectCameraImage], plus JPEG evidence bytes of the frame
  /// when (and only when) a detection cleared its threshold.
  Future<FrameDetection> detectCameraFrame(
    CameraImage frame, {
    int sensorOrientation = 0,
  }) async {
    final rgb = _frameToRgb(frame, sensorOrientation);
    if (rgb == null) {
      return FrameDetection(
        result: DetectionResult.unavailable(
          'Unsupported camera frame format: ${frame.format.group}',
        ),
      );
    }
    final result = await _detect(rgb);
    if (!result.available || result.detections.isEmpty) {
      return FrameDetection(result: result);
    }
    return FrameDetection(
      result: result,
      jpegBytes: Uint8List.fromList(img.encodeJpg(rgb, quality: 85)),
    );
  }

  Future<DetectionResult> _detect(img.Image source) async {
    if (_inFlight) {
      return const DetectionResult.unavailable(
        'Inference already in progress.',
      );
    }
    _inFlight = true;
    try {
      return await _detectInner(source);
    } finally {
      _inFlight = false;
    }
  }

  Future<DetectionResult> _detectInner(img.Image source) async {
    if (!await ensureLoaded()) {
      return DetectionResult.unavailable(_loadError);
    }
    final stopwatch = Stopwatch()..start();
    try {
      final letterbox = Letterbox.fit(source.width, source.height, inputSize);
      final input = _preprocess(source, letterbox);
      final interpreter = _interpreter!;
      final outputTensor = interpreter.getOutputTensor(0);
      final shape = outputTensor.shape;
      final output = Float32List(shape.reduce((a, b) => a * b));
      // ByteBuffers bypass tflite_flutter's per-element list
      // conversion, a large share of the ~900 ms field latency.
      interpreter.run(input, output.buffer);
      final flat = output;
      final detections = parseYoloOutput(
        flat,
        shape: shape,
        letterbox: letterbox,
      );
      stopwatch.stop();
      return DetectionResult(
        detections: detections,
        latencyMs: stopwatch.elapsedMilliseconds,
        available: true,
      );
    } catch (e) {
      stopwatch.stop();
      return DetectionResult.unavailable('Detection failed: $e');
    }
  }

  /// Letterbox-resize to 640x640 (grey 114 padding, as in YOLO
  /// training) and normalize to float32 NCHW [1,3,640,640] 0..1:
  /// channel-planar R plane, then G, then B (artifact-verified).
  ByteBuffer _preprocess(img.Image source, Letterbox letterbox) {
    final resizedW = (source.width * letterbox.scale).round();
    final resizedH = (source.height * letterbox.scale).round();
    final resized = img.copyResize(
      source,
      width: resizedW,
      height: resizedH,
      interpolation: img.Interpolation.linear,
    );
    final rgb = resized.getBytes(order: img.ChannelOrder.rgb);
    final plane = inputSize * inputSize;
    final input = Float32List(3 * plane)..fillRange(0, 3 * plane, 114 / 255.0);
    final padX = letterbox.padX.round();
    final padY = letterbox.padY.round();
    for (var y = 0; y < resizedH; y++) {
      final rowBase = (y + padY) * inputSize + padX;
      var src = y * resizedW * 3;
      for (var x = 0; x < resizedW; x++, src += 3) {
        final dst = rowBase + x;
        input[dst] = rgb[src] / 255.0;
        input[plane + dst] = rgb[src + 1] / 255.0;
        input[2 * plane + dst] = rgb[src + 2] / 255.0;
      }
    }
    return input.buffer;
  }

  img.Image? _cameraImageToRgb(CameraImage frame) {
    // Stride-sample big frames down to ~640 on the long side before
    // YUV conversion; full-res conversion dominated live latency.
    final step = math.max(
      1,
      (math.max(frame.width, frame.height) / inputSize).ceil(),
    );
    final width = (frame.width / step).ceil();
    final height = (frame.height / step).ceil();
    final image = img.Image(width: width, height: height, numChannels: 3);
    if (frame.planes.length == 1) {
      // BGRA8888 (iOS).
      final bytes = frame.planes[0].bytes;
      final rowStride = frame.planes[0].bytesPerRow;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final i = y * step * rowStride + x * step * 4;
          if (i + 2 >= bytes.length) continue;
          image.setPixelRgb(x, y, bytes[i + 2], bytes[i + 1], bytes[i]);
        }
      }
      return image;
    }
    if (frame.planes.length >= 3) {
      // YUV420 (Android), BT.601 conversion.
      final yPlane = frame.planes[0];
      final uPlane = frame.planes[1];
      final vPlane = frame.planes[2];
      final uvRowStride = uPlane.bytesPerRow;
      final uvPixelStride = uPlane.bytesPerPixel ?? 1;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final sx = x * step;
          final sy = y * step;
          final yValue = yPlane.bytes[sy * yPlane.bytesPerRow + sx];
          final uvIndex = (sy ~/ 2) * uvRowStride + (sx ~/ 2) * uvPixelStride;
          final uValue = uPlane.bytes[uvIndex];
          final vValue = vPlane.bytes[uvIndex];
          final r = (yValue + 1.402 * (vValue - 128)).round().clamp(0, 255);
          final g =
              (yValue - 0.344136 * (uValue - 128) - 0.714136 * (vValue - 128))
                  .round()
                  .clamp(0, 255);
          final b = (yValue + 1.772 * (uValue - 128)).round().clamp(0, 255);
          image.setPixelRgb(x, y, r, g, b);
        }
      }
      return image;
    }
    return null;
  }
}
