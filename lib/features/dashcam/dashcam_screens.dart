import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../core/theme.dart';
import '../../services/auth_service.dart';
import '../../services/detection_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/permission_service.dart';
import '../../services/report_service.dart';
import '../../widgets/fixly_widgets.dart';
import '../camera/camera_page.dart';
import 'dashcam_session.dart';

/// Dashcam entry: explains the session and starts it.
///
/// A real session needs the signed-in profile, the report service
/// and the on-device queue ([localStore]) so every auto-capture
/// lands in the offline stack with a stable report id. Without
/// them (interface-state/screenshot mode) this stays the honest
/// preview: nothing detects, records or reports.
class DashcamReadyScreen extends StatelessWidget {
  const DashcamReadyScreen({
    super.key,
    this.liveCamera = false,
    this.reportService,
    this.profile,
    this.locationService,
    this.localStore,
  });

  final bool liveCamera;
  final ReportService? reportService;
  final AuthUserProfile? profile;
  final LocationService? locationService;
  final LocalStore? localStore;

  bool get _canRun =>
      reportService != null && profile != null && localStore != null;

  @override
  Widget build(BuildContext context) {
    if (!_canRun) return _preview(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Dashcam')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SectionHeader(
              title: 'Dashcam detection',
              subtitle:
                  'Fixly watches the road with the on-device model '
                  'while you drive. Detected potholes, garbage and '
                  'sewage are captured automatically with GPS and '
                  'held as drafts on this phone — review the stack when '
                  'you stop, then send.',
            ),
            const SizedBox(height: 24),
            // No live preview here: the session must be the sole
            // camera owner. Two controllers overlapping during the
            // route transition left the session preview black with
            // no frames on Mahad's iQOO (2026-12-22).
            const RoadPlaceholder(height: 220),
            const SizedBox(height: 20),
            const InfoBanner(
              title: 'Before you drive',
              body:
                  'Mount the phone with a clear view of the road, '
                  'start the session, then leave the controls alone '
                  'until you park. Captures are held as drafts and '
                  'only send when you tap send after stopping.',
              icon: Icons.directions_car_outlined,
            ),
            const SizedBox(height: 28),
            PrimaryButton(
              label: 'Start dashcam session',
              icon: Icons.play_arrow,
              onPressed: () {
                Navigator.of(context).pushReplacement(
                  MaterialPageRoute<void>(
                    builder: (_) => DashcamLiveScreen(
                      reportService: reportService,
                      profile: profile,
                      locationService: locationService,
                      localStore: localStore,
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _preview(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Dashcam preview')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SectionHeader(
              title: 'Dashcam preview',
              subtitle:
                  'Automatic dashcam detection is not yet available. '
                  'This preview does not detect, record or report '
                  'anything.',
            ),
            const SizedBox(height: 24),
            if (liveCamera)
              const LiveCameraPreview(height: 220)
            else
              const RoadPlaceholder(height: 220),
            const SizedBox(height: 20),
            const InfoBanner(
              title: 'Not yet available',
              body:
                  'Use a photo report to send an issue to a '
                  'department in the meantime.',
              icon: Icons.directions_car_outlined,
            ),
            const SizedBox(height: 28),
            const PrimaryButton(
              label: 'Start session (not yet available)',
              icon: Icons.play_arrow,
              onPressed: null,
            ),
          ],
        ),
      ),
    );
  }
}

/// Live dashcam session: throttled on-device inference on the
/// camera frame stream, real detection boxes only, auto-capture
/// into the offline queue with cooldown/dedup, live GPS, and a
/// stop summary. Without live services this is the interface-state
/// preview and claims nothing.
class DashcamLiveScreen extends StatefulWidget {
  const DashcamLiveScreen({
    super.key,
    this.offline = false,
    this.liveCamera = false,
    this.reportService,
    this.profile,
    this.locationService,
    this.localStore,
  });

  /// Interface-state offline preview flag.
  final bool offline;

  /// Real camera preview instead of the road placeholder (preview).
  final bool liveCamera;

  final ReportService? reportService;
  final AuthUserProfile? profile;
  final LocationService? locationService;
  final LocalStore? localStore;

  bool get canRun =>
      reportService != null && profile != null && localStore != null;

  @override
  State<DashcamLiveScreen> createState() => _DashcamLiveScreenState();
}

class _DashcamLiveScreenState extends State<DashcamLiveScreen>
    with WidgetsBindingObserver {
  final DetectionService _detection = DetectionService.shared;
  final DashcamCaptureGate _gate = DashcamCaptureGate();

  CameraController? _controller;
  String? _error;
  // Permanently denied: Android shows no popup again, so the
  // error state offers Open settings instead of only Try again.
  bool _cameraPermissionPermanentlyDenied = false;
  // Serializes camera starts; watchdog/lifecycle/stop invalidate
  // the generation so late completions from a stale controller
  // are ignored and a restart queued behind a hung start runs.
  final DashcamStartGate _startGate = DashcamStartGate();
  bool _stopping = false;
  bool _streaming = false;
  bool _detecting = false;
  bool _queueing = false;
  // Inference+capture started before Stop; _endSession awaits it
  // so a capture finishing after Stop still lands in the summary
  // stack (held draft, never auto-sent).
  Future<DashcamCaptureOutcome>? _inFlightCapture;
  // Real inference/hold failures this session, shown honestly in
  // the summary instead of a false "No issues detected".
  int _captureFailures = 0;
  String? _lastCaptureFailure;
  bool _unavailableCounted = false;

  void _recordFailure(DashcamCaptureOutcome outcome) {
    _captureFailures++;
    _lastCaptureFailure = outcome.failureLabel;
    if (mounted) setState(() => _status = outcome.failureLabel);
  }
  DateTime _lastInference = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastDetectionAt;
  bool? _detectionAvailable;
  int? _latencyMs;
  List<DetectedObject> _objects = [];
  String _status = 'Watching the road…';
  GeoFix? _fix;
  StreamSubscription<GeoFix>? _gpsSub;
  Timer? _ticker;
  DateTime? _startedAt;
  Duration _elapsed = Duration.zero;
  int _framesSeen = 0;
  // Ever saw a frame this session (framesSeen resets per
  // controller for the watchdog; Stop honesty needs the total).
  bool _sawAnyFrame = false;
  int _cameraRestarts = 0;

  @override
  void initState() {
    super.initState();
    if (!widget.canRun) return;
    WidgetsBinding.instance.addObserver(this);
    _startedAt = DateTime.now();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _startedAt == null) return;
      setState(() {
        _elapsed = DateTime.now().difference(_startedAt!);
        // Boxes older than a few seconds are stale, not live.
        if (_lastDetectionAt != null &&
            DateTime.now().difference(_lastDetectionAt!) >
                const Duration(seconds: 3)) {
          _objects = [];
        }
      });
    });
    final location = widget.locationService;
    if (location != null) {
      _gpsSub = location.watchFixes().listen((fix) {
        if (mounted) setState(() => _fix = fix);
      }, onError: (_) {});
      // Seed with a one-shot fix so early captures have coordinates
      // before the stream's first position arrives.
      location.currentFix().then((fix) {
        if (mounted && fix != null && _fix == null) {
          setState(() => _fix = fix);
        }
      }).ignore();
    }
    // Preload the model so the status never sits on 'starting'
    // waiting for a first frame that may never arrive.
    _detection
        .ensureLoaded()
        .timeout(const Duration(seconds: 15), onTimeout: () => false)
        .then((loaded) {
          if (mounted && _detectionAvailable == null) {
            setState(() => _detectionAvailable = loaded);
          }
        })
        .ignore();
    _startCamera();
  }

  Future<void> _startCamera() async {
    if (_stopping) return;
    final first = _startGate.begin();
    // A start is already in progress (possibly hung): this request
    // is queued and runs when that start finishes, not dropped.
    if (first == null) return;
    var generation = first;
    while (true) {
      await _startCameraOnce(generation);
      if (!_startGate.finish(generation)) return;
      if (_stopping || !mounted) return;
      final next = _startGate.begin();
      if (next == null) return;
      generation = next;
    }
  }

  Future<void> _startCameraOnce(int generation) async {
    try {
      // Timeout does not cancel the platform open: if the camera
      // finishes opening after 10 s, dispose that late controller
      // instead of leaking it (hardware held, never streamed).
      final camera = await awaitWithLateDisposal(
        openRearCamera(),
        timeout: const Duration(seconds: 10),
        onLateValue: (late) async {
          try {
            await late.dispose();
          } catch (e) {
            _recordFailure(
              DashcamCaptureOutcome.failed(
                DashcamCaptureFailureStage.cleanup,
                e,
              ),
            );
          }
        },
      ).onError<TimeoutException>(
        (_, _) =>
            throw StateError('Camera did not start within 10 seconds.'),
      );
      if (!mounted || _stopping || !_startGate.isCurrent(generation)) {
        await camera.dispose();
        return;
      }
      final previous = _controller;
      setState(() {
        _controller = camera;
        _error = null;
        _cameraPermissionPermanentlyDenied = false;
      });
      await previous?.dispose();
      if (!mounted ||
          _stopping ||
          !_startGate.isCurrent(generation) ||
          _controller != camera) {
        return;
      }
      // Start the stream immediately, exactly like the working
      // photo CameraPage. The previous 350 ms surface delay left
      // Mahad's iQOO on a black preview with no frames and status
      // stuck on 'starting' (field test 2026-12-22 09:15).
      await _startStream(camera, generation);
    } catch (e) {
      // A stale start failing late must not overwrite the state of
      // its replacement.
      if (mounted && _startGate.isCurrent(generation)) {
        setState(() {
          _error = e is StateError ? e.message : 'Camera unavailable: $e';
          _cameraPermissionPermanentlyDenied =
              e is CameraPermissionDeniedError && e.permanentlyDenied;
        });
      }
    }
  }

  Future<void> _startStream(CameraController camera, int generation) async {
    if (_streaming && _startGate.isCurrent(generation)) return;
    _framesSeen = 0;
    // Arm the watchdog BEFORE starting: if startImageStream itself
    // hangs (never returns), the watchdog must still restart the
    // camera instead of sitting black on 'starting' forever.
    _armFrameWatchdog(camera, generation);
    try {
      // If the stream only starts after the timeout, stop that
      // late stream instead of leaving a stale controller running.
      await awaitWithLateDisposal<void>(
        camera.startImageStream((frame) => _onFrame(frame, generation)),
        timeout: const Duration(seconds: 5),
        onLateValue: (_) async {
          try {
            await camera.stopImageStream();
          } catch (e) {
            _recordFailure(
              DashcamCaptureOutcome.failed(
                DashcamCaptureFailureStage.cleanup,
                e,
              ),
            );
          }
        },
      );
      // Hung start completing after a watchdog restart: this
      // controller is stale; do not mark its replacement
      // streaming, and stop the stream it just started.
      if (!_startGate.isCurrent(generation)) {
        try {
          await camera.stopImageStream();
        } catch (_) {}
        return;
      }
      _streaming = true;
    } catch (e) {
      if (!_startGate.isCurrent(generation)) return;
      _streaming = false;
      if (mounted) {
        setState(() => _status = 'Camera stream unavailable: $e');
      }
    }
  }

  /// If the stream delivers no frames shortly after starting, the
  /// preview is black and detection can never run. Restart the
  /// camera once or twice instead of sitting on 'starting' with
  /// captured 0 forever.
  void _armFrameWatchdog(CameraController camera, int generation) {
    Future<void>.delayed(const Duration(seconds: 3), () async {
      if (!mounted ||
          _stopping ||
          !_startGate.isCurrent(generation) ||
          _controller != camera) {
        return;
      }
      if (_framesSeen > 0) return;
      if (_cameraRestarts >= 2) {
        setState(() {
          _error =
              'Camera preview is not delivering frames. '
              'End the session and try again.';
          _status = 'Camera stream stalled — no frames received';
        });
        return;
      }
      _cameraRestarts++;
      // Invalidate before cleanup: if the original start is still
      // hung (watchdog 3 s < stream timeout 5 s), its late
      // completion is stale, and the _startCamera below queues
      // behind it instead of being dropped by a _starting guard.
      _startGate.invalidate();
      setState(() {
        _error = null;
        _status = 'Restarting camera preview…';
      });
      await _stopStream();
      final old = _controller;
      _controller = null;
      await old?.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (mounted && !_stopping) await _startCamera();
    }).ignore();
  }

  Future<void> _stopStream() async {
    final camera = _controller;
    if (!_streaming || camera == null) return;
    _streaming = false;
    try {
      await camera.stopImageStream();
    } catch (_) {}
  }

  void _onFrame(CameraImage frame, int generation) {
    // Frames from a replaced controller must not count toward
    // the new controller's watchdog or run inference.
    if (!_startGate.isCurrent(generation)) return;
    _framesSeen++;
    _sawAnyFrame = true;
    final now = DateTime.now();
    // Throttled, single-flight inference: at most one run per
    // 800 ms, never overlapping. Frames in between are dropped,
    // which is the right trade while driving.
    if (_detecting ||
        _stopping ||
        now.difference(_lastInference) < const Duration(milliseconds: 800)) {
      return;
    }
    _detecting = true;
    _lastInference = now;
    final camera = _controller;
    // Captured before the async gap: if the widget is disposed
    // mid-inference (back navigation), the capture must still
    // land as a held draft instead of being dropped.
    final store = widget.localStore;
    final profile = widget.profile;
    final locationService = widget.locationService;
    _inFlightCapture = _runInference(
      frame,
      sensorOrientation: camera?.description.sensorOrientation ?? 0,
      store: store,
      profile: profile,
      locationService: locationService,
    ).whenComplete(() => _detecting = false);
  }

  /// One inference+capture attempt with a typed outcome:
  /// held / noDetection / skipped / failed(stage, error).
  /// Inference and hold errors are returned and counted, never
  /// swallowed, so Stop and the summary can show them honestly
  /// even when they happen well before the settle bound.
  Future<DashcamCaptureOutcome> _runInference(
    CameraImage frame, {
    required int sensorOrientation,
    required LocalStore? store,
    required AuthUserProfile? profile,
    required LocationService? locationService,
  }) async {
    try {
      final frameDetection = await _detection
          .detectCameraFrame(frame, sensorOrientation: sensorOrientation)
          .timeout(const Duration(seconds: 5));
      // No _stopping/mounted drop: this inference started before
      // Stop (and possibly before dispose), and its capture must
      // still be held. Only UI updates are mounted-guarded.
      final result = frameDetection.result;
      if (mounted) {
        setState(() {
          _detectionAvailable = result.available;
          _latencyMs = result.available ? result.latencyMs : null;
          _objects = result.available
              ? result.detections.map(DetectedObject.fromDetection).toList()
              : [];
          if (result.available && result.detections.isNotEmpty) {
            _lastDetectionAt = DateTime.now();
          }
        });
      }
      if (!result.available) {
        final outcome = DashcamCaptureOutcome.failed(
          DashcamCaptureFailureStage.inference,
          result.error ?? 'detection unavailable',
        );
        // Model unavailable repeats every frame; count it once
        // per session so the summary failure count stays honest.
        if (!_unavailableCounted) {
          _unavailableCounted = true;
          _recordFailure(outcome);
        }
        return outcome;
      }
      final best = result.best;
      if (best == null) return const DashcamCaptureOutcome.noDetection();
      if (frameDetection.jpegBytes == null ||
          store == null ||
          profile == null) {
        final outcome = DashcamCaptureOutcome.failed(
          DashcamCaptureFailureStage.hold,
          'detected ${best.category} but no evidence/store to hold it',
        );
        _recordFailure(outcome);
        return outcome;
      }
      final outcome = await _maybeCapture(
        best,
        frameDetection.jpegBytes!,
        store: store,
        profile: profile,
        locationService: locationService,
      );
      if (outcome.isFailure) _recordFailure(outcome);
      return outcome;
    } catch (e) {
      // Inference threw/timed out: clear boxes, count it, return
      // the failure instead of pretending nothing was detected.
      if (mounted) {
        setState(() {
          _detectionAvailable = false;
          _objects = [];
        });
      }
      final outcome = DashcamCaptureOutcome.failed(
        DashcamCaptureFailureStage.inference,
        e,
      );
      _recordFailure(outcome);
      return outcome;
    }
  }

  /// GPS fix usable for a capture: present and no older than 30 s
  /// (at driving speed an older fix is a different place).
  GeoFix? get _captureFix {
    final fix = _fix;
    if (fix == null || fix.capturedAt == null) return fix;
    return DateTime.now().difference(fix.capturedAt!).abs() <=
            const Duration(seconds: 30)
        ? fix
        : null;
  }

  Future<DashcamCaptureOutcome> _maybeCapture(
    Detection detection,
    List<int> jpeg, {
    required LocalStore store,
    required AuthUserProfile profile,
    required LocationService? locationService,
  }) async {
    // No _stopping check: new frames are already blocked in
    // _onFrame once stopping; a capture already in flight when
    // Stop is pressed must finish holding + recording.
    if (_queueing) return const DashcamCaptureOutcome.skipped();
    final now = DateTime.now();
    final fix = _captureFix;
    final decision = _gate.check(
      category: detection.category,
      now: now,
      latitude: fix?.latitude,
      longitude: fix?.longitude,
    );
    switch (decision) {
      case DashcamGateDecision.cooldown:
        return const DashcamCaptureOutcome.skipped();
      case DashcamGateDecision.duplicateNearby:
        if (mounted) {
          setState(
            () => _status =
                '${detection.category} already captured nearby — skipped',
          );
        }
        return const DashcamCaptureOutcome.skipped();
      case DashcamGateDecision.stackFull:
        if (mounted) {
          setState(
            () => _status =
                'Capture stack full (${_gate.maxCaptures}) — stop to review',
          );
        }
        return const DashcamCaptureOutcome.skipped();
      case DashcamGateDecision.accepted:
        break;
    }
    _queueing = true;
    final id = const Uuid().v4();
    String? evidencePath;
    try {
      // Evidence JPEG of the exact frame that produced the
      // detection, retained on device; its hash goes in the report.
      final tempDir = await Directory.systemTemp.createTemp('fixly-dashcam');
      final tempFile = File('${tempDir.path}/$id.jpg');
      await tempFile.writeAsBytes(jpeg, flush: true);
      evidencePath = await store.retainEvidence(tempFile.path, id);
      final photoHash = await store.hashEvidence(evidencePath);
      await tempDir.delete(recursive: true).catchError((_) => tempDir);

      String? reverseLocality;
      if (fix != null && locationService != null) {
        reverseLocality = await locationService
            .reverseAddress(fix.latitude, fix.longitude)
            .timeout(const Duration(seconds: 3), onTimeout: () => null);
      }
      final fixWithLocality = fix == null
          ? null
          : GeoFix(
              latitude: fix.latitude,
              longitude: fix.longitude,
              accuracyM: fix.accuracyM,
              capturedAt: fix.capturedAt,
              isMocked: fix.isMocked,
              reverseLocality: reverseLocality,
              exactAddress: reverseLocality,
            );
      final resolved = resolveLocality(
        citizenLocality: '',
        fix: fixWithLocality,
        fromGallery: false,
        now: now,
      );
      final locality = resolved.locality.isNotEmpty
          ? resolved.locality
          : fix != null
          ? '${fix.latitude.toStringAsFixed(5)}, '
                '${fix.longitude.toStringAsFixed(5)}'
          : 'Location unavailable (dashcam)';
      await store.enqueueHeld(
        id: id,
        citizenId: profile.uid,
        citizenName: profile.name.trim().isEmpty ? 'Citizen' : profile.name,
        category: detection.category,
        locality: locality,
        description:
            'Auto-detected by dashcam: ${detection.label} at '
            '${(detection.confidence * 100).round()}% confidence.',
        source: 'dashcam',
        latitude: fix?.latitude,
        longitude: fix?.longitude,
        gpsAccuracyM: fix?.accuracyM,
        gpsCapturedAt: fix?.capturedAt,
        gpsMocked: fix?.isMocked ?? false,
        localityVerified: resolved.verified,
        localitySource: resolved.source,
        gpsFlags: fix == null ? const ['no-gps'] : fix.flagsAt(now),
        photoHash: photoHash,
        evidencePath: evidencePath,
      );
      final record = DashcamCaptureRecord(
        id: id,
        category: detection.category,
        label: detection.label,
        confidence: detection.confidence,
        capturedAt: now,
        latitude: fix?.latitude,
        longitude: fix?.longitude,
        gpsAccuracyM: fix?.accuracyM,
        locality: reverseLocality,
        evidencePath: evidencePath,
      );
      _gate.record(record);
      if (mounted) {
        setState(
          () => _status =
              'Held draft ${record.category} ${record.confidenceLabel} · '
              '#${record.shortId}',
        );
      }
      return DashcamCaptureOutcome.held(record);
    } catch (e) {
      // Not recorded in the gate: the same issue may be captured
      // again on a later frame instead of being suppressed.
      if (evidencePath != null) {
        await File(
          evidencePath,
        ).delete().catchError((_) => File(evidencePath!));
      }
      // Returned and counted by the caller, not swallowed:
      // the summary must not claim no issues when holding failed.
      return DashcamCaptureOutcome.failed(
        DashcamCaptureFailureStage.hold,
        e,
      );
    } finally {
      _queueing = false;
    }
  }

  Future<void> _endSession() async {
    if (_stopping) return;
    _stopping = true;
    _startGate.invalidate();
    await _stopStream();
    // Let an inference/capture already in flight finish holding
    // its draft and recording it, so the summary stack is complete.
    // The wait does not cancel the capture: if it outlasts the
    // bound (slow geocode/evidence write), the summary is told a
    // capture is still pending instead of claiming completeness.
    final settle = await settleInFlightCapture(_inFlightCapture);
    final pendingCapture = settle == DashcamSettleOutcome.pending
        ? _inFlightCapture!
        : null;
    // Snapshot NOW, before any further await, and pass the
    // snapshot (not the live fields) through the Navigator
    // builder. A pending capture landing during GPS/camera
    // cleanup below counts itself once in the summary; if the
    // builder re-read _captureFailures after that landing, the
    // same failure would be counted twice. Likewise a pending
    // held record is added by the summary, deduped by id.
    final capturesSnapshot = _gate.accepted;
    var failedSnapshot = _captureFailures;
    var lastFailureSnapshot = _lastCaptureFailure;
    final elapsedSnapshot = _elapsed;
    // Typed outcomes: a settled failure was already counted by
    // _runInference and shows immediately (no 12 s wait); an
    // unexpected throw (settle failed) is counted here; a pending
    // capture carries its typed outcome to the summary, which
    // shows held/no-detection/failure when it lands.
    if (settle == DashcamSettleOutcome.failed) {
      failedSnapshot++;
      lastFailureSnapshot = 'Last capture could not finish.';
    }
    // Camera-open/permission failure, no frames ever, or model
    // unavailable/never ready at Stop counted no capture attempt;
    // count it once here so the summary cannot claim no issues.
    final stopFailure = dashcamStopFailureLabel(
      cameraError: _error,
      sawAnyFrame: _sawAnyFrame,
      detectionAvailable: _detectionAvailable,
      unavailableAlreadyCounted: _unavailableCounted,
      hasPendingCapture: pendingCapture != null,
    );
    if (stopFailure != null) {
      failedSnapshot++;
      lastFailureSnapshot = stopFailure;
    }
    await _gpsSub?.cancel();
    _ticker?.cancel();
    final camera = _controller;
    _controller = null;
    try {
      await camera?.dispose();
    } catch (e) {
      // Cleanup failure must not block the summary; show it there.
      failedSnapshot++;
      lastFailureSnapshot = 'Camera cleanup failed: $e';
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => DashcamSummaryScreen(
          captures: capturesSnapshot,
          pendingCapture: pendingCapture,
          failedCaptures: failedSnapshot,
          lastFailure: lastFailureSnapshot,
          elapsed: elapsedSnapshot,
          reportService: widget.reportService,
          profile: widget.profile,
          localStore: widget.localStore,
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.canRun || _stopping) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _startGate.invalidate();
      final camera = _controller;
      _controller = null;
      _streaming = false;
      _objects = [];
      camera?.dispose();
      if (mounted) setState(() => _status = 'Paused — app in background');
    } else if (state == AppLifecycleState.resumed) {
      _startCamera();
    }
  }

  @override
  void dispose() {
    _startGate.invalidate();
    if (widget.canRun) WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _gpsSub?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.canRun) return _preview(context);
    final camera = _controller;
    final fix = _fix;
    return Scaffold(
      backgroundColor: FixlyColors.dark,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Row(
              children: [
                const Icon(
                  Icons.fiber_manual_record,
                  color: Colors.redAccent,
                  size: 18,
                ),
                const SizedBox(width: 8),
                const Text(
                  'Dashcam session',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const Spacer(),
                Text(
                  formatSessionElapsed(_elapsed),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_error != null)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const RoadPlaceholder(height: 340, borderRadius: 24),
                  const SizedBox(height: 12),
                  Text(
                    'Camera unavailable: $_error',
                    style: const TextStyle(color: Color(0xFFD1E2D6)),
                  ),
                  const SizedBox(height: 12),
                  PrimaryButton(
                    label: 'Try again',
                    icon: Icons.refresh,
                    onPressed: _startCamera,
                  ),
                  if (_cameraPermissionPermanentlyDenied)
                    TextButton(
                      // Returning from settings resumes the app,
                      // which restarts the camera via lifecycle.
                      onPressed: () =>
                          const PermissionHandlerGateway().openSettings(),
                      child: const Text(
                        'Open settings',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                ],
              )
            else if (camera != null && camera.value.isInitialized)
              // Plain AspectRatio preview, identical to the working
              // photo CameraPage. The FittedBox/SizedBox wrapper
              // rendered black/invisible on Mahad's iQOO while the
              // photo camera preview worked (2026-12-22 field test).
              ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: AspectRatio(
                  aspectRatio: 1 / camera.value.aspectRatio,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CameraPreview(camera),
                      if (_objects.isNotEmpty)
                        CustomPaint(
                          painter: ObjectDetectionPainter(objects: _objects),
                        ),
                    ],
                  ),
                ),
              )
            else
              const RoadPlaceholder(height: 340, borderRadius: 24),
            const SizedBox(height: 16),
            Text(
              _framesSeen == 0
                  ? 'Camera preview starting — no frames yet…'
                  : 'Camera preview live · $_framesSeen frames received',
              style: const TextStyle(color: Color(0xFFD1E2D6), fontSize: 14),
            ),
            const SizedBox(height: 4),
            Text(
              _detectionAvailable == null
                  ? 'Starting on-device detection…'
                  : _detectionAvailable!
                  ? 'AI detection on (${_detection.backend})'
                        '${_latencyMs == null ? '' : ' · ${_latencyMs}ms'}'
                  : 'AI model unavailable — nothing will be captured. '
                        'End the session and use a photo report.',
              style: const TextStyle(color: Color(0xFFD1E2D6), fontSize: 14),
            ),
            const SizedBox(height: 8),
            Text(
              fix == null
                  ? 'GPS: waiting for a fix — captures will be marked '
                        'GPS unavailable'
                  : 'GPS: ${fix.label}${fix.isMocked ? ' · mock location flagged' : ''}',
              style: const TextStyle(color: Color(0xFFD1E2D6), fontSize: 14),
            ),
            const SizedBox(height: 8),
            Text(
              'Captured this session: ${_gate.count}'
              '${_gate.isFull ? ' (stack full)' : ''}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _status,
              style: const TextStyle(color: Color(0xFFD1E2D6), fontSize: 14),
            ),
            if (_gate.accepted.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final capture in _gate.accepted.reversed.take(3))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '${capture.category} ${capture.confidenceLabel} · '
                    '#${capture.shortId} · ${capture.locationLabel}',
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
            ],
            const SizedBox(height: 24),
            PrimaryButton(
              label: 'End session',
              icon: Icons.stop,
              onPressed: _stopping ? null : _endSession,
            ),
            const SizedBox(height: 14),
            const Text(
              'Use controls only while parked.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFD1E2D6)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _preview(BuildContext context) {
    return Scaffold(
      backgroundColor: FixlyColors.dark,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
              'Dashcam preview',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 28),
            const Text(
              'Detection not yet available',
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              widget.offline
                  ? 'Offline preview — nothing is being recorded, '
                        'detected or queued.'
                  : 'Preview only — nothing is being recorded or '
                        'detected.',
              style: const TextStyle(fontSize: 16, color: Color(0xFFD1E2D6)),
            ),
            const SizedBox(height: 24),
            if (widget.liveCamera)
              const LiveCameraPreview(height: 340)
            else
              const RoadPlaceholder(height: 340, borderRadius: 24),
            const SizedBox(height: 36),
            PrimaryButton(
              label: 'End session',
              icon: Icons.stop,
              onPressed: () {
                Navigator.of(context).pushReplacement(
                  MaterialPageRoute<void>(
                    builder: (_) => const DashcamSummaryScreen(),
                  ),
                );
              },
            ),
            const SizedBox(height: 14),
            const Text(
              'Use controls only while parked.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFD1E2D6)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Summary after a dashcam session: every auto-capture with its
/// classification, confidence, report id and GPS, queued on the
/// device until sent. False positives can be discarded here before
/// anything reaches a department.
class DashcamSummaryScreen extends StatefulWidget {
  const DashcamSummaryScreen({
    super.key,
    this.captures = const [],
    this.pendingCapture,
    this.failedCaptures = 0,
    this.lastFailure,
    this.elapsed,
    this.reportService,
    this.profile,
    this.localStore,
  });

  final List<DashcamCaptureRecord> captures;

  /// A capture that was still finishing when Stop's settle bound
  /// expired. Resolves to its record once the held draft lands
  /// (or null if it produced none). While pending, the summary
  /// must not claim a complete stack, and Send stays disabled so
  /// the unseen draft cannot be released unreviewed.
  final Future<DashcamCaptureOutcome>? pendingCapture;

  /// Inference/hold/cleanup failures already known at Stop.
  /// Non-zero means the summary must not claim no issues.
  final int failedCaptures;
  final String? lastFailure;
  final Duration? elapsed;
  final ReportService? reportService;
  final AuthUserProfile? profile;
  final LocalStore? localStore;

  @override
  State<DashcamSummaryScreen> createState() => _DashcamSummaryScreenState();
}

class _DashcamSummaryScreenState extends State<DashcamSummaryScreen> {
  final Set<String> _discarded = {};
  late final List<DashcamCaptureRecord> _captures = [...widget.captures];
  bool _pendingCapture = false;
  bool _pendingFailed = false;
  late int _failedCaptures = widget.failedCaptures;
  late String? _lastFailure = widget.lastFailure;
  bool get _hasFailures => _pendingFailed || _failedCaptures > 0;
  bool _sending = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    final pending = widget.pendingCapture;
    if (pending != null) {
      _pendingCapture = true;
      pending.then(
        (outcome) {
          if (!mounted) return;
          setState(() {
            _pendingCapture = false;
            switch (outcome.kind) {
              case DashcamCaptureOutcomeKind.held:
                final record = outcome.record!;
                if (!_captures.any((c) => c.id == record.id)) {
                  _captures.add(record);
                }
              case DashcamCaptureOutcomeKind.failed:
                _pendingFailed = true;
                _failedCaptures++;
                _lastFailure = outcome.failureLabel;
              case DashcamCaptureOutcomeKind.noDetection:
              case DashcamCaptureOutcomeKind.skipped:
                break;
            }
          });
        },
        onError: (Object e) {
          // Unexpected throw: recover honestly, Send re-enabled,
          // any landed held draft stays held, never auto-sent.
          if (!mounted) return;
          setState(() {
            _pendingCapture = false;
            _pendingFailed = true;
            _failedCaptures++;
            _lastFailure = 'Last capture could not finish: $e';
          });
        },
      ).ignore();
    }
  }

  bool get _live => widget.localStore != null;

  PendingReport? _pendingFor(String id) {
    final store = widget.localStore;
    if (store == null) return null;
    for (final report in store.heldReports) {
      if (report.id == id) return report;
    }
    for (final report in store.pendingReports) {
      if (report.id == id) return report;
    }
    return null;
  }

  String _stateLabel(DashcamCaptureRecord capture) {
    if (_discarded.contains(capture.id)) return 'Discarded';
    final store = widget.localStore;
    final pending = _pendingFor(capture.id);
    if (pending == null) return 'Sent';
    if (store != null && store.heldReports.any((r) => r.id == capture.id)) {
      return 'Held draft — not sent';
    }
    return pending.isTerminal ? 'Failed — retry from Reports' : 'Queued';
  }

  Future<void> _discard(DashcamCaptureRecord capture) async {
    await widget.localStore?.removeHeld(capture.id);
    await widget.localStore?.removePending(capture.id);
    final evidence = capture.evidencePath;
    if (evidence != null) {
      await File(evidence).delete().catchError((_) => File(evidence));
    }
    if (mounted) setState(() => _discarded.add(capture.id));
  }

  Future<void> _sendQueued() async {
    final store = widget.localStore;
    final service = widget.reportService;
    final profile = widget.profile;
    if (store == null || service == null || profile == null) return;
    setState(() {
      _sending = true;
      _message = null;
    });
    try {
      // Send releases exactly the reviewed captures listed here
      // (not discarded); any other held draft on the phone —
      // unseen in this summary — stays held, never released.
      final reviewedIds = _captures
          .where((c) => !_discarded.contains(c.id))
          .map((c) => c.id)
          .toSet();
      final sent = await store.releaseHeldAndFlush(
        service,
        citizenId: profile.uid,
        onlyIds: reviewedIds,
      );
      if (!mounted) return;
      final stillQueued = _captures
          .where((c) => !_discarded.contains(c.id) && _pendingFor(c.id) != null)
          .length;
      setState(
        () => _message = stillQueued == 0
            ? 'All captures sent.'
            : 'Sent $sent report(s). $stillQueued capture(s) still '
                  'held/queued on this phone — send again when you '
                  'reconnect. Held drafts never auto-send.',
      );
    } catch (e) {
      if (mounted) setState(() => _message = 'Send failed: $e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_live) return _previewSummary(context);
    final queued = _captures
        .where((c) => !_discarded.contains(c.id) && _pendingFor(c.id) != null)
        .length;
    return Scaffold(
      appBar: AppBar(title: const Text('Session summary')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            SectionHeader(
              // Never claim "No issues detected" while a capture
              // is still finishing or failed to finish.
              title: _captures.isNotEmpty
                  ? '${_captures.length} capture(s) this session'
                  : _pendingCapture
                  ? 'Checking last capture…'
                  : _hasFailures
                  ? 'Session summary'
                  : 'No issues detected',
              subtitle:
                  '${widget.elapsed == null ? '' : 'Session ${formatSessionElapsed(widget.elapsed!)}. '}'
                  '${_captures.isNotEmpty ? 'Held as drafts on this phone — nothing auto-sends. Discard anything that is not a real issue, then send.' : _pendingCapture ? 'One capture from just before Stop is still finishing, so this summary is not complete yet.' : _hasFailures ? 'Some captures could not finish, so this summary may be incomplete.' : 'The model found nothing above its confidence threshold on this drive.'}',
            ),
            const SizedBox(height: 20),
            if (_pendingCapture) ...[
              const InfoBanner(
                title: 'One capture still finishing',
                body:
                    'A detection from just before Stop is still being '
                    'held as a draft on this phone. It will appear '
                    'here when ready (or in My Reports if you leave) '
                    'and is never auto-sent. Send is paused until '
                    'you can review it.',
                icon: Icons.hourglass_top_outlined,
              ),
              const SizedBox(height: 16),
            ],
            if (_hasFailures) ...[
              InfoBanner(
                title: 'Last capture could not finish',
                body:
                    '$_failedCaptures capture attempt(s) failed '
                    'this session${_lastFailure == null ? '' : ' (last: $_lastFailure)'} '
                    'and are not listed here. If a held draft did '
                    'land on this phone it will be in My Reports — '
                    'held drafts never auto-send. Send below '
                    'applies only to the captures listed here.',
                icon: Icons.error_outline,
              ),
              const SizedBox(height: 16),
            ],
            for (final capture in _captures) ...[
              _CaptureTile(
                capture: capture,
                stateLabel: _stateLabel(capture),
                onDiscard:
                    _discarded.contains(capture.id) ||
                        _pendingFor(capture.id) == null
                    ? null
                    : () => _discard(capture),
              ),
              const SizedBox(height: 12),
            ],
            if (_message != null) ...[
              InfoBanner(
                title: 'Sync',
                body: _message!,
                icon: Icons.cloud_upload_outlined,
              ),
              const SizedBox(height: 16),
            ],
            if (queued > 0)
              PrimaryButton(
                label: _pendingCapture
                    ? 'Waiting for finishing capture…'
                    : _sending
                    ? 'Sending…'
                    : 'Send $queued held report(s) now',
                icon: Icons.send_outlined,
                onPressed: _sending || _pendingCapture ? null : _sendQueued,
              ),
            const SizedBox(height: 12),
            SecondaryButton(
              label: 'Done',
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewSummary(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Session summary')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const SectionHeader(
              title: 'Preview ended',
              subtitle:
                  'Dashcam detection is not yet available, so no '
                  'detections were recorded and nothing was sent.',
            ),
            const SizedBox(height: 28),
            PrimaryButton(
              label: 'Done',
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }
}

class _CaptureTile extends StatelessWidget {
  const _CaptureTile({
    required this.capture,
    required this.stateLabel,
    required this.onDiscard,
  });

  final DashcamCaptureRecord capture;
  final String stateLabel;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    final evidence = capture.evidencePath;
    final time =
        '${capture.capturedAt.hour.toString().padLeft(2, '0')}:'
        '${capture.capturedAt.minute.toString().padLeft(2, '0')}:'
        '${capture.capturedAt.second.toString().padLeft(2, '0')}';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: FixlyColors.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (evidence != null && File(evidence).existsSync())
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.file(
                File(evidence),
                width: 72,
                height: 72,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox(width: 72),
              ),
            )
          else
            const Icon(Icons.image_not_supported_outlined, size: 40),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${capture.category} · ${capture.confidenceLabel}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: FixlyColors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '#${capture.shortId} · $time · $stateLabel',
                  style: const TextStyle(fontSize: 13, color: FixlyColors.sub),
                ),
                const SizedBox(height: 2),
                Text(
                  capture.locationLabel,
                  style: const TextStyle(fontSize: 13, color: FixlyColors.sub),
                ),
              ],
            ),
          ),
          if (onDiscard != null)
            IconButton(
              tooltip: 'Discard capture',
              icon: const Icon(Icons.delete_outline),
              onPressed: onDiscard,
            ),
        ],
      ),
    );
  }
}
