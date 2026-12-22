import 'dart:async';
import 'dart:math' as math;

/// Worst-case budget for an in-flight capture to finish holding
/// its draft after Stop: inference timeout 5 s + reverse-geocode
/// timeout 3 s + evidence write/hash/enqueueHeld. The old 8 s
/// bound could expire before the capture recorded, so the stop
/// summary missed it (the draft was still held safely).
const Duration dashcamSettleTimeout = Duration(seconds: 12);

/// Waits (bounded) for an inference/capture that was already in
/// flight when the driver pressed Stop, so its held draft is
/// recorded before the summary stack is shown. A timeout or error
/// never blocks ending the session; the draft, if held, stays
/// sendable from My Reports and never auto-sends.

/// Outcome of waiting for an in-flight capture at Stop. [pending]
/// means the capture is still finishing (the wait does not cancel
/// it): its held draft may land after the summary opens, so the
/// summary must say so instead of claiming a complete stack.
enum DashcamSettleOutcome { none, settled, pending, failed }

Future<DashcamSettleOutcome> settleInFlightCapture(
  Future<Object?>? inFlight, {
  Duration timeout = dashcamSettleTimeout,
}) async {
  if (inFlight == null) return DashcamSettleOutcome.none;
  try {
    await inFlight.timeout(timeout);
    return DashcamSettleOutcome.settled;
  } on TimeoutException {
    return DashcamSettleOutcome.pending;
  } catch (_) {
    return DashcamSettleOutcome.failed;
  }
}

/// Where a dashcam capture attempt failed, for honest display.
enum DashcamCaptureFailureStage { inference, hold, cleanup }

/// Typed result of one inference+capture attempt. Failures are
/// values, never swallowed: the session counts them and the
/// summary shows them instead of claiming "No issues detected"
/// when inference or holding a draft actually failed.
enum DashcamCaptureOutcomeKind { held, noDetection, skipped, failed }

class DashcamCaptureOutcome {
  const DashcamCaptureOutcome.held(this.record)
    : kind = DashcamCaptureOutcomeKind.held,
      stage = null,
      error = null;
  const DashcamCaptureOutcome.noDetection()
    : kind = DashcamCaptureOutcomeKind.noDetection,
      record = null,
      stage = null,
      error = null;
  const DashcamCaptureOutcome.skipped()
    : kind = DashcamCaptureOutcomeKind.skipped,
      record = null,
      stage = null,
      error = null;
  const DashcamCaptureOutcome.failed(this.stage, this.error)
    : kind = DashcamCaptureOutcomeKind.failed,
      record = null;

  final DashcamCaptureOutcomeKind kind;
  final DashcamCaptureRecord? record;
  final DashcamCaptureFailureStage? stage;
  final Object? error;

  bool get isFailure => kind == DashcamCaptureOutcomeKind.failed;

  String get failureLabel => switch (stage) {
    DashcamCaptureFailureStage.inference => 'Detection failed: $error',
    DashcamCaptureFailureStage.hold => 'Could not hold capture: $error',
    DashcamCaptureFailureStage.cleanup => 'Camera cleanup failed: $error',
    null => 'Capture failed: $error',
  };
}

/// Session-level failure still present at Stop that no capture
/// attempt counted: camera open/permission failure ([cameraError]
/// is set for both, and for the no-frames watchdog giving up),
/// a stream that never delivered a frame, or a model that was
/// unavailable / never became ready. Returns the label to count
/// once in the summary, or null when detection genuinely ran —
/// otherwise Stop would map these to a false "No issues
/// detected". Model-unavailable already counted by an inference
/// attempt ([unavailableAlreadyCounted]), and a still-pending
/// capture (its typed outcome counts itself in the summary),
/// must not be counted again here.
String? dashcamStopFailureLabel({
  required String? cameraError,
  required bool sawAnyFrame,
  required bool? detectionAvailable,
  required bool unavailableAlreadyCounted,
  required bool hasPendingCapture,
}) {
  if (cameraError != null) return 'Camera unavailable: $cameraError';
  if (!sawAnyFrame) {
    return 'Camera delivered no frames — detection never ran.';
  }
  if (hasPendingCapture || unavailableAlreadyCounted) return null;
  if (detectionAvailable == false) {
    return 'AI model unavailable — nothing could be captured.';
  }
  if (detectionAvailable == null) {
    return 'AI detection never became ready — nothing was checked.';
  }
  return null;
}

/// Awaits [future] with a [timeout] that does not cancel it.
///
/// A plain `future.timeout(...)` abandons the underlying work:
/// a camera that finishes opening after the timeout would be
/// handed to nobody and leak (never disposed, hardware held).
/// Here, if the value arrives after the timeout, [onLateValue]
/// runs on it (dispose it) instead. Errors after the timeout
/// are swallowed — the [TimeoutException] already reported.
Future<T> awaitWithLateDisposal<T>(
  Future<T> future, {
  required Duration timeout,
  required FutureOr<void> Function(T value) onLateValue,
}) async {
  var timedOut = false;
  future.then((value) {
    if (!timedOut) return;
    // Late cleanup (dispose/stop) failing must never surface as
    // an unhandled error or crash the session: the timeout was
    // already reported, and the caller records cleanup failure
    // through its own callback state if it needs to show it.
    Future<void>.sync(() => onLateValue(value)).ignore();
  }, onError: (Object _) {});
  try {
    return await future.timeout(timeout);
  } on TimeoutException {
    timedOut = true;
    rethrow;
  }
}

/// Serializes dashcam camera starts and guards against stale
/// completions.
///
/// The frame watchdog (3 s) can fire while a start is still hung
/// awaiting the stream timeout (5 s). A plain `_starting` bool
/// dropped that restart, leaving a black preview. Here a start
/// requested while one is in progress is queued and runs when the
/// in-flight start finishes (serialized cleanup/retry), and
/// [invalidate] (watchdog restart, lifecycle pause, stop, dispose)
/// makes late completions from the old controller stale so they
/// cannot mutate state or count frames for its replacement.
class DashcamStartGate {
  int _generation = 0;
  int? _activeGeneration;
  bool _restartQueued = false;

  bool get inProgress => _activeGeneration != null;
  bool get restartQueued => _restartQueued;

  /// Begins a start, returning its generation, or queues a restart
  /// and returns null when a start is already in progress.
  int? begin() {
    if (inProgress) {
      _restartQueued = true;
      return null;
    }
    _activeGeneration = ++_generation;
    return _activeGeneration;
  }

  /// Whether [generation] is still the live start/controller.
  bool isCurrent(int generation) => generation == _generation;

  /// Marks any in-flight or running controller stale and drops a
  /// queued restart. A later [begin] (e.g. watchdog retry, resume)
  /// queues behind the hung start instead of being dropped.
  void invalidate() {
    _generation++;
    _restartQueued = false;
  }

  /// Finishes the start for [generation]; returns true when a
  /// restart was queued behind it and the caller must start again.
  bool finish(int generation) {
    if (generation != _activeGeneration) return false;
    _activeGeneration = null;
    final restart = _restartQueued;
    _restartQueued = false;
    return restart;
  }
}

/// Pure dashcam session logic: capture records plus the
/// cooldown/dedup gate that decides whether a live detection
/// becomes a queued report. Kept free of camera/Firebase types so
/// the driving rules are unit tested directly.

/// One auto-captured dashcam detection, queued on the device as a
/// report with this stable [id] (the Firestore document id once it
/// syncs). Everything shown in the session summary comes from the
/// real detection and GPS fix at capture time.
class DashcamCaptureRecord {
  const DashcamCaptureRecord({
    required this.id,
    required this.category,
    required this.label,
    required this.confidence,
    required this.capturedAt,
    this.latitude,
    this.longitude,
    this.gpsAccuracyM,
    this.locality,
    this.evidencePath,
  });

  /// Stable report id, generated before queueing.
  final String id;

  /// Report category, e.g. `Pothole`.
  final String category;

  /// Raw model label, e.g. `pothole`.
  final String label;

  /// Model confidence 0..1 at capture.
  final double confidence;
  final DateTime capturedAt;
  final double? latitude;
  final double? longitude;
  final double? gpsAccuracyM;

  /// Reverse-geocoded locality when available, else null (the
  /// queued report then carries the coordinates as its locality
  /// text so it is never location-less in the queue).
  final String? locality;

  /// Retained evidence JPEG on this device.
  final String? evidencePath;

  String get shortId => id.length <= 8 ? id : id.substring(0, 6).toUpperCase();

  String get confidenceLabel => '${(confidence * 100).round()}%';

  String get locationLabel {
    if (latitude == null || longitude == null) return 'GPS unavailable';
    final coords =
        '${latitude!.toStringAsFixed(5)}, ${longitude!.toStringAsFixed(5)}';
    final place = locality?.trim();
    return (place == null || place.isEmpty) ? coords : '$place · $coords';
  }
}

/// Great-circle distance in metres.
double haversineMeters(double lat1, double lon1, double lat2, double lon2) {
  const earthRadiusM = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLon = (lon2 - lon1) * math.pi / 180;
  final a =
      math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return earthRadiusM * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}

/// Why the gate refused a detection, for honest session status.
enum DashcamGateDecision { accepted, cooldown, duplicateNearby, stackFull }

/// Cooldown + dedup for auto-capture while driving.
///
/// The same physical issue stays in frame for many inference runs,
/// so without this gate one pothole would queue dozens of reports:
/// - any capture suppresses the next for [minCaptureGap];
/// - the same category is suppressed for [sameCategoryCooldown]
///   regardless of distance (the object just captured is still
///   passing through the frame);
/// - after that, the same category within [dedupRadiusM] of an
///   earlier capture this session is a duplicate (slow traffic /
///   stopped at a light next to the same hole), unless
///   [dedupWindow] has passed, after which it may be captured
///   again (e.g. driving the same road later in the session).
/// With no GPS fix, distance dedup cannot run and the time
/// cooldowns alone apply — the capture is still queued, honestly
/// marked GPS-unavailable, rather than dropped.
class DashcamCaptureGate {
  DashcamCaptureGate({
    this.minCaptureGap = const Duration(seconds: 5),
    this.sameCategoryCooldown = const Duration(seconds: 20),
    this.dedupRadiusM = 25,
    this.dedupWindow = const Duration(minutes: 10),
    this.maxCaptures = 50,
  });

  final Duration minCaptureGap;
  final Duration sameCategoryCooldown;
  final double dedupRadiusM;
  final Duration dedupWindow;
  final int maxCaptures;

  final List<DashcamCaptureRecord> _accepted = [];

  List<DashcamCaptureRecord> get accepted => List.unmodifiable(_accepted);
  int get count => _accepted.length;
  bool get isFull => _accepted.length >= maxCaptures;

  DashcamGateDecision check({
    required String category,
    required DateTime now,
    double? latitude,
    double? longitude,
  }) {
    if (isFull) return DashcamGateDecision.stackFull;
    for (final previous in _accepted) {
      final elapsed = now.difference(previous.capturedAt);
      if (elapsed < minCaptureGap) return DashcamGateDecision.cooldown;
      if (previous.category != category) continue;
      if (elapsed < sameCategoryCooldown) {
        return DashcamGateDecision.cooldown;
      }
      if (elapsed < dedupWindow &&
          latitude != null &&
          longitude != null &&
          previous.latitude != null &&
          previous.longitude != null &&
          haversineMeters(
                latitude,
                longitude,
                previous.latitude!,
                previous.longitude!,
              ) <
              dedupRadiusM) {
        return DashcamGateDecision.duplicateNearby;
      }
    }
    return DashcamGateDecision.accepted;
  }

  /// Records an accepted capture. Call only after [check] accepted
  /// and the report is queued, so a failed queue write does not
  /// suppress a retry of the same issue.
  void record(DashcamCaptureRecord capture) => _accepted.add(capture);

  /// Removes a capture the citizen discarded from the summary, so
  /// its dedup footprint goes with it.
  void forget(String id) => _accepted.removeWhere((c) => c.id == id);
}

/// `mm:ss` / `h:mm:ss` session clock.
String formatSessionElapsed(Duration elapsed) {
  final totalSeconds = elapsed.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}
