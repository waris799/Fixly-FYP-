import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';

import '../../core/theme.dart';
import '../../models/capture.dart';
import '../../services/auth_service.dart';
import '../../services/detection_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/report_service.dart';
import '../../widgets/fixly_widgets.dart';
import '../states/state_screens.dart';
import 'camera_page.dart';

/// Opens the real capture path and continues to the AI review
/// screen with the captured/picked photo.
///
/// Camera: pushes [CameraPage] (live detection overlay + still
/// detection); gallery: the system photo picker (no camera
/// permission needed), then on-device detection on the picked photo. Cancelling either returns
/// to the caller without navigating.
Future<void> openPhotoCapture(
  BuildContext context, {
  required bool fromGallery,
  required ReportService? reportService,
  required AuthUserProfile? profile,
  LocationService? locationService,
  LocalStore? localStore,
}) async {
  CapturedImage? capture;
  if (fromGallery) {
    try {
      final image = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 82,
        maxWidth: 1800,
      );
      if (image != null) {
        // Real on-device detection on the picked photo; when the
        // model is unavailable the review screen says so and the
        // citizen picks the category manually.
        final file = File(image.path);
        DetectionResult result;
        try {
          result = await DetectionService.shared.detectImageBytes(
            await file.readAsBytes(),
          );
        } catch (e) {
          result = DetectionResult.unavailable('$e');
        }
        capture = CapturedImage(
          file,
          CaptureSource.gallery,
          category: result.best?.category,
          detections: result.detections,
          detectionLatencyMs: result.available ? result.latencyMs : null,
          detectionAvailable: result.available,
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gallery unavailable: $e')));
      }
      return;
    }
  } else {
    capture = await Navigator.of(context).push<CapturedImage>(
      MaterialPageRoute<CapturedImage>(
        builder: (pageContext) => CameraPage(
          onCaptured: (image) => Navigator.of(pageContext).pop(image),
        ),
      ),
    );
  }
  if (capture == null || !context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PhotoAiReviewScreen(
        reportService: reportService,
        profile: profile,
        capture: capture,
        locationService: locationService,
        localStore: localStore,
      ),
    ),
  );
}

/// Photo report entry screen (wireframe capture placeholder).
///
/// In the live app the permission screens go straight to
/// [openPhotoCapture]; this screen remains the interface state and,
/// when live services are injected, its button opens the same real
/// capture path. Without services it walks the mock flow.
class PhotoCaptureScreen extends StatelessWidget {
  const PhotoCaptureScreen({
    super.key,
    this.fromGallery = false,
    this.reportService,
    this.profile,
    this.locationService,
    this.localStore,
  });

  final bool fromGallery;
  final ReportService? reportService;
  final AuthUserProfile? profile;
  final LocationService? locationService;
  final LocalStore? localStore;

  bool get _live => reportService != null && profile != null;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: FixlyColors.dark,
      appBar: AppBar(
        backgroundColor: FixlyColors.dark,
        foregroundColor: Colors.white,
        title: Text(fromGallery ? 'Choose a photo' : 'Report with a photo'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Stack(
              children: [
                const RoadPlaceholder(height: 420, borderRadius: 24),
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: FixlyColors.dark.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          Icons.location_on_outlined,
                          color: Color(0xFFA9E2BD),
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Your location will be attached when available',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Text(
              'Frame the issue clearly. Fixly will classify it and attach '
              'your location automatically.',
              style: TextStyle(color: Color(0xFFD1E2D6)),
            ),
            const SizedBox(height: 28),
            PrimaryButton(
              label: fromGallery ? 'Use this photo' : 'Capture photo',
              icon: fromGallery ? Icons.photo_outlined : Icons.camera_alt,
              onPressed: () {
                if (_live) {
                  openPhotoCapture(
                    context,
                    fromGallery: fromGallery,
                    reportService: reportService,
                    profile: profile,
                    locationService: locationService,
                    localStore: localStore,
                  );
                } else {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const PhotoAiReviewScreen(),
                    ),
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// AI review: suggested category the citizen can confirm or change.
/// Also the manual report form ([manual] = true, reached from
/// "Report manually instead"), which submits with source `manual`
/// instead of `photo`.
///
/// With a real [capture], the captured photo is shown, a GPS fix is
/// requested through [locationService] and attached to the report
/// document as latitude/longitude (the locality text stays editable
/// either way), and the evidence file is retained on device with
/// its SHA-256 hash stored on the report (Spark: no Storage, so
/// `photoUrl` stays null). If submission fails and a [localStore]
/// is injected, the report is queued offline and flushed later.
class PhotoAiReviewScreen extends StatefulWidget {
  const PhotoAiReviewScreen({
    super.key,
    this.reportService,
    this.profile,
    this.manual = false,
    this.capture,
    this.locationService,
    this.localStore,
  });

  final ReportService? reportService;
  final AuthUserProfile? profile;
  final bool manual;
  final CapturedImage? capture;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  State<PhotoAiReviewScreen> createState() => _PhotoAiReviewScreenState();
}

class _PhotoAiReviewScreenState extends State<PhotoAiReviewScreen> {
  late String? _category = _initialCategory();
  final _localityController = TextEditingController();
  final _descriptionController = TextEditingController();
  bool _busy = false;
  String? _error;
  GeoFix? _fix;
  bool _fixRequested = false;
  bool _fixLoading = false;
  bool _localityAutoFilled = false;

  bool get _live => widget.reportService != null && widget.profile != null;

  String? _initialCategory() {
    final suggested = widget.capture?.category;
    return (suggested != null && reportCategories.contains(suggested))
        ? suggested
        : null;
  }

  @override
  void initState() {
    super.initState();
    if (_live && widget.locationService != null) {
      _fixRequested = true;
      _fixLoading = true;
      widget.locationService!.currentFix().then((fix) {
        if (!mounted) return;
        setState(() {
          _fix = fix;
          _fixLoading = false;
          // Auto-fill the locality textbox from the reverse-geocoded
          // GPS fix so the citizen does not have to type it. Only
          // when the box is still empty: never overwrite text the
          // citizen already entered. The value stays editable.
          final reverse =
              (fix?.exactAddress?.trim().isNotEmpty ?? false)
              ? fix!.exactAddress!.trim()
              : fix?.reverseLocality?.trim();
          if (reverse != null &&
              reverse.isNotEmpty &&
              _localityController.text.trim().isEmpty) {
            _localityController.text = reverse;
            _localityAutoFilled = true;
          }
        });
      });
    }
  }

  @override
  void dispose() {
    _localityController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  String get _source {
    if (widget.manual) return 'manual';
    return widget.capture?.source.firestoreValue ?? 'photo';
  }

  Future<void> _send() async {
    final category = _category;
    if (category == null) return;
    final now = DateTime.now();
    final resolved = resolveLocality(
      citizenLocality: _localityController.text,
      fix: _fix,
      fromGallery: widget.capture?.source == CaptureSource.gallery,
      now: now,
    );
    final locality = resolved.locality;
    // Explicit-reject a blank or leading-empty area segment
    // (", Sahiwal"): the next segment must not be promoted to
    // the routing area. canonicalLocality returns '' for both.
    if (canonicalLocality(locality).isEmpty) {
      setState(
        () => _error =
            'Enter the area first in the locality '
            '(for example "Model Town, Lahore") so the '
            'department can find this issue.',
      );
      return;
    }
    if (!_live) {
      // Mock interface flow (screenshots/tests): no backend call.
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => PhotoSentScreen(category: category),
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final profile = widget.profile!;
    final description = _descriptionController.text;
    // One stable id generated before the first submit and carried
    // into the offline queue on failure: if the write succeeds but
    // its acknowledgement is lost, the queued replay targets the
    // same document instead of creating a duplicate.
    final reportId = const Uuid().v4();

    // Retain + hash the evidence on device before submitting, so
    // both the live report and a queued offline copy carry the hash.
    String? evidencePath;
    String? photoHash;
    final capture = widget.capture;
    final store = widget.localStore;
    if (capture != null && store != null) {
      try {
        evidencePath = await store.retainEvidence(capture.file.path, reportId);
        photoHash = await store.hashEvidence(evidencePath);
      } catch (_) {
        // Evidence retention is best effort; the report still goes.
        evidencePath = capture.file.path;
      }
    }

    try {
      final id = await widget.reportService!.createReport(
        reportId: reportId,
        citizenId: profile.uid,
        citizenName: profile.name,
        category: category,
        locality: locality,
        description: description,
        source: _source,
        latitude: _fix?.latitude,
        longitude: _fix?.longitude,
        gpsAccuracyM: _fix?.accuracyM,
        gpsCapturedAt: _fix?.capturedAt,
        gpsMocked: _fix?.isMocked ?? false,
        localityVerified: resolved.verified,
        localitySource: resolved.source,
        gpsFlags: _fix?.flagsAt(now) ?? const ['no-gps'],
        photoHash: photoHash,
      );
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => PhotoSentScreen(
            category: category,
            reportId: id,
            department: departmentForCategory(category),
          ),
        ),
      );
    } on ReportException catch (e) {
      // Offline queue ONLY for a reachability failure. A permission /
      // rules / validation failure while online must be shown as
      // itself: queueing it used to tell an online citizen "No
      // connection right now... when you reconnect", and the queued
      // copy then failed identically on every flush.
      if (e.queueableOffline && store != null) {
        await store.enqueue(
          id: reportId,
          citizenId: profile.uid,
          citizenName: profile.name,
          category: category,
          locality: locality,
          description: description,
          source: _source,
          latitude: _fix?.latitude,
          longitude: _fix?.longitude,
          gpsAccuracyM: _fix?.accuracyM,
          gpsCapturedAt: _fix?.capturedAt,
          gpsMocked: _fix?.isMocked ?? false,
          localityVerified: resolved.verified,
          localitySource: resolved.source,
          gpsFlags: _fix?.flagsAt(now) ?? const ['no-gps'],
          photoHash: photoHash,
          evidencePath: evidencePath,
        );
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => PhotoSentScreen(
              category: category,
              department: departmentForCategory(category),
              queued: true,
            ),
          ),
        );
        return;
      }
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _evidencePreview() {
    final capture = widget.capture;
    if (capture == null) return const RoadPlaceholder(height: 240);
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Image.file(
        capture.file,
        height: 240,
        width: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => const RoadPlaceholder(height: 240),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final suggested = _initialCategory();
    return Scaffold(
      appBar: AppBar(title: const Text('Review report')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            _evidencePreview(),
            const SizedBox(height: 20),
            if (widget.manual)
              const InfoBanner(
                title: 'Report manually',
                body: 'Pick the category that best matches this issue.',
                icon: Icons.edit_note_outlined,
              )
            else if (suggested != null)
              InfoBanner(
                title: 'AI suggestion: $suggested',
                body:
                    '${widget.capture?.detectionConfidence == null ? '' : 'Detected on this device at ${(widget.capture!.detectionConfidence! * 100).round()}% confidence${widget.capture!.detectionLatencyMs == null ? '' : ' in ${widget.capture!.detectionLatencyMs}ms'}. '}'
                    'Change the category if this is wrong.',
                icon: Icons.auto_awesome_outlined,
              )
            else if (widget.capture != null &&
                !widget.capture!.detectionAvailable)
              const InfoBanner(
                title: 'AI detection unavailable',
                body:
                    'The on-device model could not run, so no '
                    'suggestion was made. Pick the category manually.',
                icon: Icons.warning_amber_outlined,
                warning: true,
              )
            else if (widget.capture != null)
              const InfoBanner(
                title: 'No issue detected',
                body:
                    'The on-device model found nothing above its '
                    'confidence threshold in this photo. Pick the '
                    'category manually if there is an issue.',
                icon: Icons.search_off_outlined,
              )
            else
              const InfoBanner(
                title: 'Choose a category',
                body:
                    'No category was detected for this photo. '
                    'Pick the category that best matches this issue.',
                icon: Icons.category_outlined,
              ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final category in reportCategories)
                  ChoiceChip(
                    label: Text(category),
                    selected: _category == category,
                    onSelected: (_) => setState(() => _category = category),
                    selectedColor: FixlyColors.mint,
                    labelStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: _category == category
                          ? FixlyColors.green
                          : FixlyColors.sub,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _localityController,
              decoration: const InputDecoration(
                labelText: 'Locality *',
                hintText: 'Area or neighbourhood',
                prefixIcon: Icon(Icons.location_on_outlined),
              ),
            ),
            if (_fixRequested) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    _fixLoading
                        ? Icons.gps_not_fixed_outlined
                        : _fix == null
                        ? Icons.location_off_outlined
                        : Icons.gps_fixed_outlined,
                    size: 18,
                    color: FixlyColors.sub,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _fixLoading
                          ? 'Getting your location… the locality will '
                                'fill in automatically.'
                          : _fix == null
                          ? 'GPS unavailable. The locality above is what '
                                'the department will use.'
                          : 'GPS attached: ${_fix!.label}'
                                '${_fix!.reverseLocality == null ? '' : ' · ${_fix!.reverseLocality}'}'
                                '${_fix!.isMocked ? ' · mock location flagged' : ''}'
                                '${_localityAutoFilled ? ' · locality auto-filled, edit if wrong' : ''}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: FixlyColors.sub,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              controller: _descriptionController,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Description (optional)',
                hintText: 'Anything the department should know?',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              InfoBanner(
                title: 'Could not send report',
                body: _error!,
                icon: Icons.error_outline,
                warning: true,
              ),
            ],
            const SizedBox(height: 28),
            if (!widget.manual) ...[
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PhotoNoDetectionScreen(
                              reportService: widget.reportService,
                              profile: widget.profile,
                              locationService: widget.locationService,
                              localStore: widget.localStore,
                            ),
                          ),
                        );
                      },
                child: const Text(
                  'AI found nothing in this photo?',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: FixlyColors.green,
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            PrimaryButton(
              label: _busy ? 'Sending…' : 'Send report',
              icon: Icons.send_outlined,
              loading: _busy,
              onPressed: (_busy || _category == null) ? null : _send,
            ),
          ],
        ),
      ),
    );
  }
}

class PhotoSentScreen extends StatelessWidget {
  const PhotoSentScreen({
    super.key,
    required this.category,
    this.reportId,
    this.department,
    this.queued = false,
  });

  final String category;

  /// Real Firestore document id; shown in short form. Null in the
  /// mock flow and when the report was queued offline.
  final String? reportId;
  final String? department;

  /// True when the report is in the on-device offline queue and
  /// will be submitted when the connection returns.
  final bool queued;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Spacer(),
              Container(
                width: 72,
                height: 72,
                decoration: const BoxDecoration(
                  color: FixlyColors.mint,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  queued ? Icons.cloud_off_outlined : Icons.check,
                  size: 38,
                  color: FixlyColors.green,
                ),
              ),
              const SizedBox(height: 24),
              SectionHeader(
                title: queued ? 'Report queued' : 'Report sent',
                subtitle: queued
                    ? 'Fixly could not be reached just now. Your '
                          '$category report is saved on this device and '
                          'will be sent to '
                          '${department ?? 'the responsible department'} '
                          'automatically when the connection returns.'
                    : reportId == null
                    ? 'Your $category report was assigned to the '
                          'responsible department. Follow its progress in '
                          'My Reports.'
                    : 'Your $category report #${shortReportId(reportId!)} '
                          'was routed to ${department ?? 'the responsible department'}. '
                          'Follow its progress in My Reports.',
              ),
              const Spacer(),
              PrimaryButton(
                label: 'Done',
                onPressed: () =>
                    Navigator.of(context).popUntil((route) => route.isFirst),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
