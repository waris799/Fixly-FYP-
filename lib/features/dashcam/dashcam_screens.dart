import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../widgets/fixly_widgets.dart';
import '../camera/camera_page.dart';
import '../states/state_screens.dart';

/// Dashcam preview: automatic detection is not yet available, so
/// this screen only shows the camera preview (when [liveCamera])
/// and says so plainly. No GPS, sync, detection or session state
/// is claimed, and starting a session is disabled.
class DashcamReadyScreen extends StatelessWidget {
  const DashcamReadyScreen({super.key, this.liveCamera = false});

  final bool liveCamera;

  @override
  Widget build(BuildContext context) {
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
            const SizedBox(height: 28),
            const Text(
              'Preview other states',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: FixlyColors.ink,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                const _StateChip(
                  label: 'Waiting for GPS',
                  screen: DashcamWaitingGpsScreen(),
                ),
                _StateChip(
                  label: 'Offline ready',
                  screen: DashcamOfflineReadyScreen(liveCamera: liveCamera),
                ),
                _StateChip(
                  label: 'Live offline',
                  screen: DashcamLiveOfflineScreen(liveCamera: liveCamera),
                ),
                const _StateChip(
                  label: 'Camera error',
                  screen: DashcamErrorScreen(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Dashcam session preview. Detection is not wired yet, so there
/// is no live indicator, timer, detection box, counter or GPS/sync
/// claim — only the camera preview and an honest notice.
class DashcamLiveScreen extends StatelessWidget {
  const DashcamLiveScreen({
    super.key,
    this.offline = false,
    this.liveCamera = false,
  });

  /// Kept for the offline preview state; nothing is queued either way.
  final bool offline;

  /// Real camera preview instead of the road placeholder.
  final bool liveCamera;

  @override
  Widget build(BuildContext context) {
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
              offline
                  ? 'Offline preview — nothing is being recorded, '
                        'detected or queued.'
                  : 'Preview only — nothing is being recorded or '
                        'detected.',
              style: const TextStyle(fontSize: 16, color: Color(0xFFD1E2D6)),
            ),
            const SizedBox(height: 24),
            if (liveCamera)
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

/// Summary after leaving the dashcam preview: nothing was recorded.
class DashcamSummaryScreen extends StatelessWidget {
  const DashcamSummaryScreen({super.key});

  @override
  Widget build(BuildContext context) {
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

/// Tappable chip on the ready screen that previews another dashcam state.
class _StateChip extends StatelessWidget {
  const _StateChip({required this.label, required this.screen});

  final String label;
  final Widget screen;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      label: Text(label),
      backgroundColor: Colors.white,
      side: const BorderSide(color: FixlyColors.line),
      labelStyle: const TextStyle(
        fontWeight: FontWeight.w700,
        color: FixlyColors.green,
      ),
      onPressed: () {
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => screen));
      },
    );
  }
}
