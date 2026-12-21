import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/theme.dart';
import '../../models/capture.dart';
import '../../widgets/fixly_widgets.dart';

export '../../models/capture.dart' show CaptureSource, CapturedImage;

/// Opens the rear camera at medium resolution. Throws when permission
/// is denied or no camera exists; callers show the error state.
Future<CameraController> _openRearCamera() async {
  var permission = await Permission.camera.status;
  if (!permission.isGranted) permission = await Permission.camera.request();
  if (!permission.isGranted) {
    throw StateError(
      'Camera permission is required. You can enable it in Android settings.',
    );
  }
  final devices = await availableCameras();
  if (devices.isEmpty) {
    throw StateError('No camera was found on this device.');
  }
  final rear = devices.firstWhere(
    (d) => d.lensDirection == CameraLensDirection.back,
    orElse: () => devices.first,
  );
  final camera = CameraController(
    rear,
    ResolutionPreset.medium,
    enableAudio: false,
  );
  await camera.initialize();
  return camera;
}

/// Live rear-camera preview for the dashcam screens.
///
/// Falls back to the road placeholder (with the reason underneath)
/// when the camera cannot start, so the dashcam interface states
/// still render on devices/emulators without a usable camera.
/// Automatic detection is not wired on this branch, so no
/// detection overlay is drawn over the preview.
class LiveCameraPreview extends StatefulWidget {
  const LiveCameraPreview({super.key, this.height = 340});

  final double height;

  @override
  State<LiveCameraPreview> createState() => _LiveCameraPreviewState();
}

class _LiveCameraPreviewState extends State<LiveCameraPreview>
    with WidgetsBindingObserver {
  CameraController? _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  Future<void> _start() async {
    try {
      final camera = await _openRearCamera();
      if (!mounted) {
        await camera.dispose();
        return;
      }
      final previous = _controller;
      setState(() {
        _controller = camera;
        _error = null;
      });
      await previous?.dispose();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      final camera = _controller;
      _controller = null;
      camera?.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _start();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = _controller;
    if (camera != null && camera.value.isInitialized) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: SizedBox(
          height: widget.height,
          width: double.infinity,
          child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: camera.value.previewSize?.height ?? 720,
              height: camera.value.previewSize?.width ?? 1280,
              child: CameraPreview(camera),
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RoadPlaceholder(height: widget.height, borderRadius: 24),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            'Camera preview unavailable: $_error',
            style: const TextStyle(color: Color(0xFFD1E2D6), fontSize: 13),
          ),
        ],
      ],
    );
  }
}

class TargetReticlePainter extends CustomPainter {
  TargetReticlePainter({this.color = FixlyColors.lime});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final height = size.height;

    // Center target reticle box frame
    final rect = Rect.fromLTRB(36, height * 0.22, width - 36, height * 0.68);

    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.6
      ..strokeCap = StrokeCap.square;

    const cornerLen = 26.0;

    // Top-Left corner
    canvas.drawLine(
      rect.topLeft,
      rect.topLeft + const Offset(cornerLen, 0),
      paint,
    );
    canvas.drawLine(
      rect.topLeft,
      rect.topLeft + const Offset(0, cornerLen),
      paint,
    );

    // Top-Right corner
    canvas.drawLine(
      rect.topRight,
      rect.topRight + const Offset(-cornerLen, 0),
      paint,
    );
    canvas.drawLine(
      rect.topRight,
      rect.topRight + const Offset(0, cornerLen),
      paint,
    );

    // Bottom-Left corner
    canvas.drawLine(
      rect.bottomLeft,
      rect.bottomLeft + const Offset(cornerLen, 0),
      paint,
    );
    canvas.drawLine(
      rect.bottomLeft,
      rect.bottomLeft + const Offset(0, -cornerLen),
      paint,
    );

    // Bottom-Right corner
    canvas.drawLine(
      rect.bottomRight,
      rect.bottomRight + const Offset(-cornerLen, 0),
      paint,
    );
    canvas.drawLine(
      rect.bottomRight,
      rect.bottomRight + const Offset(0, -cornerLen),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Real camera capture page (team repo): photo mode, gallery pick,
/// and dashcam video mode.
///
/// A captured/picked image is handed to [onCaptured]; the photo
/// report flow then shows the review screen, where the citizen
/// selects the category. Automatic detection is not wired on this
/// branch: no detection boxes, labels or suggested category are
/// produced here, and the dashcam badge says so plainly. The
/// proven on-device model path lives on the apk-tflite-build
/// branch; it needs its model asset and native dependencies
/// before it can be wired in honestly.
class CameraPage extends StatefulWidget {
  const CameraPage({
    super.key,
    required this.onCaptured,
    this.isDashcamMode = false,
  });

  final ValueChanged<CapturedImage> onCaptured;
  final bool isDashcamMode;

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> with WidgetsBindingObserver {
  CameraController? _controller;
  bool _loading = true;
  bool _taking = false;
  bool _isRecording = false;
  late bool _isDashcamMode;
  String? _error;

  @override
  void initState() {
    super.initState();
    _isDashcamMode = widget.isDashcamMode;
    WidgetsBinding.instance.addObserver(this);
    _startCamera();
  }

  Future<void> _startCamera() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final camera = await _openRearCamera();
      if (!mounted) {
        await camera.dispose();
        return;
      }
      final previous = _controller;
      _controller = camera;
      if (previous != null) await previous.dispose();

      setState(() {
        _loading = false;
        _error = null;
      });

      if (_isDashcamMode) {
        await _startRecording();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is StateError ? e.message : 'Camera unavailable: $e';
        _loading = false;
      });
    }
  }

  Future<void> _startRecording() async {
    final camera = _controller;
    if (camera == null ||
        !camera.value.isInitialized ||
        camera.value.isRecordingVideo) {
      return;
    }
    try {
      await camera.startVideoRecording();
      if (mounted) setState(() => _isRecording = true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start video recording: $e')),
        );
      }
    }
  }

  Future<void> _stopRecording() async {
    final camera = _controller;
    if (camera == null || !camera.value.isRecordingVideo) return;
    setState(() => _taking = true);
    try {
      final file = await camera.stopVideoRecording();
      if (!mounted) return;
      setState(() => _isRecording = false);
      widget.onCaptured(
        CapturedImage(File(file.path), CaptureSource.dashcam),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Stop recording failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _taking = false);
    }
  }

  Future<void> _toggleMode(bool videoMode) async {
    if (_isDashcamMode == videoMode) return;
    if (_isRecording) {
      await _stopRecording();
    }
    if (!mounted) return;
    setState(() => _isDashcamMode = videoMode);
    if (videoMode) {
      await _startRecording();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      final camera = _controller;
      _controller = null;
      _isRecording = false;
      camera?.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _startCamera();
    }
  }

  Future<void> _takePhoto() async {
    final camera = _controller;
    if (_taking || camera == null || !camera.value.isInitialized) return;
    setState(() => _taking = true);
    try {
      final photo = await camera.takePicture();
      if (!mounted) return;
      widget.onCaptured(
        CapturedImage(
          File(photo.path),
          _isDashcamMode ? CaptureSource.dashcam : CaptureSource.camera,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Capture failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _taking = false);
    }
  }

  Future<void> _pickGallery() async {
    try {
      final image = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 82,
        maxWidth: 1800,
      );
      if (image != null && mounted) {
        widget.onCaptured(
          CapturedImage(File(image.path), CaptureSource.gallery),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gallery unavailable: $e')));
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = _controller;
    return Scaffold(
      backgroundColor: FixlyColors.dark,
      appBar: AppBar(
        backgroundColor: FixlyColors.dark,
        foregroundColor: Colors.white,
        elevation: 0,
        leading: Padding(
          padding: const EdgeInsets.all(8),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white, size: 20),
              onPressed: () => Navigator.pop(context),
            ),
          ),
        ),
        title: const Text(
          'Camera',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
        actions: [
          IconButton(
            tooltip: _isDashcamMode
                ? 'Switch to Photo Mode'
                : 'Switch to Dashcam Mode',
            icon: Icon(
              _isDashcamMode
                  ? Icons.camera_alt_outlined
                  : Icons.videocam_outlined,
              color: Colors.white,
            ),
            onPressed: () => _toggleMode(!_isDashcamMode),
          ),
        ],
      ),
      body: Column(
        children: [
          // Live camera viewport
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _loading
                    ? const Center(
                        child: CircularProgressIndicator(
                          color: FixlyColors.lime,
                        ),
                      )
                    : _error != null
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            Icons.no_photography_outlined,
                            color: Colors.white,
                            size: 46,
                          ),
                          const SizedBox(height: 12),
                          Padding(
                            padding: const EdgeInsets.all(18),
                            child: Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: FixlyColors.lime,
                              foregroundColor: FixlyColors.dark,
                            ),
                            onPressed: _startCamera,
                            child: const Text('Try again'),
                          ),
                          TextButton(
                            onPressed: openAppSettings,
                            child: const Text(
                              'Open settings',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                          TextButton(
                            onPressed: _pickGallery,
                            child: const Text(
                              'Upload from gallery instead',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        ],
                      )
                    : camera != null && camera.value.isInitialized
                    ? Center(
                        child: AspectRatio(
                          aspectRatio: camera.value.aspectRatio,
                          child: CameraPreview(camera),
                        ),
                      )
                    : const Center(
                        child: Text(
                          'Camera unavailable',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),

                // Target reticle corner brackets overlay
                Positioned.fill(
                  child: CustomPaint(painter: TargetReticlePainter()),
                ),

                // Live dashcam indicator badge
                if (_isRecording)
                  Positioned(
                    top: 16,
                    left: 16,
                    right: 16,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(30),
                        border: Border.all(
                          color: Colors.redAccent.withValues(alpha: 0.8),
                          width: 1.5,
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.fiber_manual_record,
                            color: Colors.redAccent,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'REC · Dashcam Active',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: FixlyColors.lime,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'Detection not yet available',
                              style: TextStyle(
                                color: FixlyColors.dark,
                                fontWeight: FontWeight.bold,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // Bottom controls
          Container(
            color: FixlyColors.dark,
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 36),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _isDashcamMode
                      ? 'Recording only — automatic detection is not '
                            'yet available'
                      : 'Center the issue in the frame',
                  style: const TextStyle(
                    color: Color(0xFFD1E2D6),
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                      tooltip: 'Upload from gallery',
                      icon: const Icon(
                        Icons.photo_library_outlined,
                        color: Colors.white,
                        size: 28,
                      ),
                      onPressed: _pickGallery,
                    ),
                    GestureDetector(
                      onTap: _taking || _loading || _error != null
                          ? null
                          : (_isDashcamMode && _isRecording
                                ? _stopRecording
                                : _takePhoto),
                      child: Container(
                        width: 78,
                        height: 78,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3.5),
                        ),
                        padding: const EdgeInsets.all(4),
                        child: Container(
                          decoration: const BoxDecoration(
                            color: FixlyColors.lime,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            _isDashcamMode && _isRecording
                                ? Icons.stop_rounded
                                : Icons.camera_alt,
                            color: FixlyColors.dark,
                            size: 32,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: _isDashcamMode
                          ? 'Dashcam Video Mode'
                          : 'Photo Mode',
                      icon: Icon(
                        _isDashcamMode
                            ? Icons.videocam
                            : Icons.photo_camera_outlined,
                        color: FixlyColors.lime,
                        size: 28,
                      ),
                      onPressed: () => _toggleMode(!_isDashcamMode),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
