import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/report.dart';
import '../../services/auth_service.dart';
import '../../services/connectivity_service.dart';
import '../../services/local_store.dart';
import '../../services/location_service.dart';
import '../../services/report_service.dart';
import '../../core/theme.dart';
import '../../widgets/fixly_widgets.dart';
import '../auth/auth_screens.dart';
import '../states/state_screens.dart';
import '../reports/report_details_screen.dart';

/// Citizen shell with Home / Reports / Account bottom navigation.
class CitizenShell extends StatefulWidget {
  const CitizenShell({
    super.key,
    this.authService,
    this.profile,
    this.reportService,
    this.locationService,
    this.localStore,
    this.connectivityService,
  });

  final AuthService? authService;
  final AuthUserProfile? profile;

  /// When injected with [profile], reports are live Firestore data;
  /// otherwise the shell shows the mock interface data.
  final ReportService? reportService;

  /// GPS + offline queue for the photo report flow (live app).
  final LocationService? locationService;
  final LocalStore? localStore;

  /// Reconnect events that auto-flush the offline queue. Null in the
  /// live app means the real plugin service; tests inject a fake.
  /// Only used when the live queue services above are injected, so
  /// mock/screenshot shells never touch the platform plugin.
  final ConnectivityService? connectivityService;

  @override
  State<CitizenShell> createState() => _CitizenShellState();
}

class _CitizenShellState extends State<CitizenShell>
    with WidgetsBindingObserver {
  int _index = 0;
  StreamSubscription<bool>? _connectivitySub;

  bool get _liveQueue =>
      widget.localStore != null &&
      widget.reportService != null &&
      widget.profile != null;

  void _flushQueue({bool ignoreBackoff = false}) {
    if (!_liveQueue) return;
    widget.localStore!
        .flushPending(
          widget.reportService!,
          citizenId: widget.profile!.uid,
          ignoreBackoff: ignoreBackoff,
        )
        .ignore();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Flush any reports queued offline on a previous session.
    _flushQueue();
    // Offline auto-mode: resend automatically the moment a link
    // comes back, instead of only on next app start / sign-in
    // (the old behaviour behind "waiting to sync" while online).
    // flushPending itself respects backoff/terminal state, and a
    // fresh queued report has neither, so it sends immediately.
    if (_liveQueue) {
      final connectivity =
          widget.connectivityService ?? PluginConnectivityService();
      _connectivitySub = connectivity.onlineChanges.listen(
        (online) {
          if (online) _flushQueue(ignoreBackoff: true);
        },
        // A plugin failure must never break the shell; the
        // lifecycle-resume flush below still covers reconnects.
        onError: (_) {},
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning to the app (e.g. after toggling airplane mode or
    // joining Wi-Fi in Settings) is a reconnect the plugin stream
    // may have missed while backgrounded.
    if (state == AppLifecycleState.resumed) {
      _flushQueue(ignoreBackoff: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          CitizenHomeScreen(
            reportService: widget.reportService,
            profile: widget.profile,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
          MyReportsScreen(
            onGoHome: () => setState(() => _index = 0),
            reportService: widget.reportService,
            profile: widget.profile,
            localStore: widget.localStore,
          ),
          CitizenAccountScreen(
            authService: widget.authService,
            profile: widget.profile,
            reportService: widget.reportService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.description_outlined),
            selectedIcon: Icon(Icons.description),
            label: 'Reports',
          ),
          NavigationDestination(
            icon: Icon(Icons.person_outline),
            selectedIcon: Icon(Icons.person),
            label: 'Account',
          ),
        ],
      ),
    );
  }
}

class CitizenHomeScreen extends StatelessWidget {
  const CitizenHomeScreen({
    super.key,
    this.reportService,
    this.profile,
    this.locationService,
    this.localStore,
  });

  final ReportService? reportService;
  final AuthUserProfile? profile;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const FixlyLogo(),
          const SizedBox(height: 28),
          const Text.rich(
            TextSpan(
              style: TextStyle(
                fontSize: 40,
                fontWeight: FontWeight.w800,
                color: FixlyColors.ink,
                height: 1.08,
              ),
              children: [
                TextSpan(text: 'Make your city\n'),
                TextSpan(
                  text: 'better',
                  style: TextStyle(color: FixlyColors.green),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'Help your city find potholes as you drive.',
            style: TextStyle(fontSize: 16, color: FixlyColors.sub),
          ),
          const SizedBox(height: 26),
          Container(
            decoration: BoxDecoration(
              color: FixlyColors.dark,
              borderRadius: BorderRadius.circular(26),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const RoadPlaceholder(height: 170, borderRadius: 26),
                Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Dashcam',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        profile != null && localStore != null
                            ? 'Auto-detect potholes, garbage and sewage '
                                  'while you drive. Captures queue on '
                                  'this phone for your review.'
                            : 'Preview only — automatic detection is '
                                  'not yet available.',
                        style: const TextStyle(color: Color(0xFFD1E2D6)),
                      ),
                      const SizedBox(height: 20),
                      PrimaryButton(
                        label: profile != null && localStore != null
                            ? 'Start dashcam'
                            : 'Preview dashcam',
                        icon: Icons.add_road,
                        onPressed: () {
                          // Camera + location permission gates
                          // (official system popups), then the
                          // dashcam session: on-device detection,
                          // auto-capture into the offline queue,
                          // summary on stop.
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => CameraPermissionScreen(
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
              ],
            ),
          ),
          const SizedBox(height: 28),
          const Text(
            'Report with a photo',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w800,
              color: FixlyColors.ink,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _PhotoOption(
                  icon: Icons.camera_alt_outlined,
                  label: 'Use camera',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CameraPermissionScreen(
                          flow: PermissionFlow.photoCamera,
                          reportService: reportService,
                          profile: profile,
                          locationService: locationService,
                          localStore: localStore,
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _PhotoOption(
                  icon: Icons.photo_outlined,
                  label: 'Upload photo',
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CameraPermissionScreen(
                          flow: PermissionFlow.photoGallery,
                          reportService: reportService,
                          profile: profile,
                          locationService: locationService,
                          localStore: localStore,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PhotoOption extends StatelessWidget {
  const _PhotoOption({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: FixlyColors.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: FixlyColors.green, size: 28),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: FixlyColors.ink,
                      ),
                    ),
                  ),
                  const Icon(Icons.chevron_right, color: FixlyColors.sub),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MyReportsScreen extends StatefulWidget {
  const MyReportsScreen({
    super.key,
    this.reports = mockReports,
    this.onGoHome,
    this.reportService,
    this.profile,
    this.localStore,
  });

  /// Mock reports shown when no live service/profile is injected
  /// (screenshots and interface states).
  final List<Report> reports;

  /// Switches the shell back to Home from the empty state.
  final VoidCallback? onGoHome;

  final ReportService? reportService;
  final AuthUserProfile? profile;

  /// Offline queue: queued count banner + flush when opened live.
  final LocalStore? localStore;

  @override
  State<MyReportsScreen> createState() => _MyReportsScreenState();
}

class _MyReportsScreenState extends State<MyReportsScreen> {
  String _tab = 'All';
  String _query = '';
  final _searchController = TextEditingController();
  int _retryCount = 0;

  bool get _live => widget.reportService != null && widget.profile != null;

  @override
  void initState() {
    super.initState();
    if (_live && widget.localStore != null) {
      widget.localStore!
          .flushPending(widget.reportService!, citizenId: widget.profile!.uid)
          .ignore();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<Report> _visible(List<Report> reports) {
    final byTab = _tab == 'All'
        ? reports
        : reports.where((r) => r.status.tab == _tab).toList();
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return byTab;
    return byTab
        .where(
          (r) =>
              r.title.toLowerCase().contains(query) ||
              r.id.toLowerCase().contains(query) ||
              r.locationLabel.toLowerCase().contains(query) ||
              r.status.label.toLowerCase().contains(query),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    if (!_live) return _buildList(widget.reports, mock: true);
    return StreamBuilder<List<Report>>(
      // _retryCount in the key restarts the stream after an error.
      key: ValueKey(_retryCount),
      stream: widget.reportService!.watchMyReports(widget.profile!.uid),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildList(
            const [],
            error:
                'Could not load your reports. '
                'Check your connection and try again.',
          );
        }
        if (!snapshot.hasData) {
          return const SafeArea(
            child: Center(child: CircularProgressIndicator()),
          );
        }
        return _buildList(snapshot.data!);
      },
    );
  }

  Widget _buildList(
    List<Report> allReports, {
    bool mock = false,
    String? error,
  }) {
    final reports = _visible(allReports);
    final awaiting = allReports
        .where((r) => r.status == ReportStatus.awaitingVerification)
        .length;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const SectionHeader(
            title: 'My Reports',
            subtitle: 'Track reports from dashcam and photos.',
          ),
          const SizedBox(height: 22),
          FixlyTabs(
            labels: const ['All', 'Active', 'Awaiting', 'Verified'],
            selected: _tab,
            onChanged: (tab) => setState(() => _tab = tab),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _searchController,
            onChanged: (value) => setState(() => _query = value),
            decoration: const InputDecoration(
              hintText: 'Search reports or localities',
              prefixIcon: Icon(Icons.search),
            ),
          ),
          const SizedBox(height: 18),
          if (error != null) ...[
            InfoBanner(
              title: 'Reports unavailable',
              body: error,
              icon: Icons.error_outline,
              warning: true,
            ),
            const SizedBox(height: 12),
            SecondaryButton(
              label: 'Try again',
              onPressed: () => setState(() => _retryCount++),
            ),
            const SizedBox(height: 18),
          ] else if (mock) ...[
            const InfoBanner(
              title: '1 report waiting to sync',
              body: 'Fixly sends queued reports when you reconnect.',
            ),
            const SizedBox(height: 18),
          ] else ...[
            if (widget.localStore != null)
              ValueListenableBuilder<int>(
                valueListenable: widget.localStore!.pendingCount,
                builder: (context, queued, _) {
                  if (queued == 0) return const SizedBox.shrink();
                  return Column(
                    children: [
                      InfoBanner(
                        title: queued == 1
                            ? '1 report waiting to sync'
                            : '$queued reports waiting to sync',
                        body:
                            'Fixly sends queued reports automatically '
                            'when the connection returns.',
                        icon: Icons.cloud_off_outlined,
                        warning: true,
                      ),
                      const SizedBox(height: 12),
                      SecondaryButton(
                        label: 'Send now',
                        onPressed: () => widget.localStore!
                            .flushPending(
                              widget.reportService!,
                              citizenId: widget.profile!.uid,
                              force: true,
                            )
                            .ignore(),
                      ),
                      const SizedBox(height: 18),
                    ],
                  );
                },
              ),
            if (widget.localStore != null)
              ValueListenableBuilder<int>(
                valueListenable: widget.localStore!.heldCount,
                builder: (context, held, _) {
                  if (held == 0) return const SizedBox.shrink();
                  return Column(
                    children: [
                      InfoBanner(
                        title: held == 1
                            ? '1 held dashcam draft'
                            : '$held held dashcam drafts',
                        body:
                            'Held drafts never auto-send. '
                            'Send them when you are ready.',
                        icon: Icons.directions_car_outlined,
                        warning: true,
                      ),
                      const SizedBox(height: 12),
                      SecondaryButton(
                        label: 'Send held drafts now',
                        onPressed: () => widget.localStore!
                            .releaseHeldAndFlush(
                              widget.reportService!,
                              citizenId: widget.profile!.uid,
                            )
                            .ignore(),
                      ),
                      const SizedBox(height: 18),
                    ],
                  );
                },
              ),
            if (awaiting > 0) ...[
              InfoBanner(
                title: awaiting == 1
                    ? '1 report awaiting your verification'
                    : '$awaiting reports awaiting your verification',
                body: 'Open the report to verify the repair or reopen it.',
                icon: Icons.verified_outlined,
              ),
              const SizedBox(height: 18),
            ],
          ],
          if (error == null && reports.isEmpty)
            ReportsEmptyState(
              searching: _query.trim().isNotEmpty,
              onGoHome: widget.onGoHome,
              onClearSearch: () => setState(() {
                _query = '';
                _searchController.clear();
              }),
            )
          else
            for (final report in reports) ...[
              ReportCard(
                report: report,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReportDetailsScreen(
                        report: report,
                        reportService: widget.reportService,
                        profile: widget.profile,
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
            ],
        ],
      ),
    );
  }
}

class CitizenAccountScreen extends StatefulWidget {
  const CitizenAccountScreen({
    super.key,
    this.authService,
    this.profile,
    this.reportService,
    this.locationService,
    this.localStore,
  });

  final AuthService? authService;
  final AuthUserProfile? profile;
  final ReportService? reportService;
  final LocationService? locationService;
  final LocalStore? localStore;

  @override
  State<CitizenAccountScreen> createState() => _CitizenAccountScreenState();
}

class _CitizenAccountScreenState extends State<CitizenAccountScreen> {
  late final AuthService _auth = widget.authService ?? FirebaseAuthService();
  bool _busy = false;
  String? _error;

  Future<void> _signOut() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _auth.signOut();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => SignInScreen(
            authService: _auth,
            reportService: widget.reportService,
            locationService: widget.locationService,
            localStore: widget.localStore,
          ),
        ),
        (route) => false,
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final displayName = (profile == null || profile.name.isEmpty)
        ? 'Mahad Akbar'
        : profile.name;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const FixlyLogo(),
          const SizedBox(height: 28),
          SectionHeader(title: 'Account', subtitle: '$displayName · Citizen'),
          const SizedBox(height: 24),
          DetailRow(
            icon: Icons.mail_outline,
            title: 'Email',
            subtitle: profile?.email ?? 'mahad@example.com',
          ),
          const SizedBox(height: 28),
          if (_error != null) ...[
            InfoBanner(
              title: 'Could not sign out',
              body: _error!,
              icon: Icons.error_outline,
              warning: true,
            ),
            const SizedBox(height: 16),
          ],
          SecondaryButton(
            label: _busy ? 'Signing out…' : 'Sign out',
            loading: _busy,
            onPressed: _busy ? null : _signOut,
          ),
        ],
      ),
    );
  }
}

/// My Reports empty state (wireframe 26), also used when a search or tab
/// filter matches nothing.
class ReportsEmptyState extends StatelessWidget {
  const ReportsEmptyState({
    super.key,
    this.searching = false,
    this.onGoHome,
    this.onClearSearch,
  });

  final bool searching;
  final VoidCallback? onGoHome;
  final VoidCallback? onClearSearch;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: FixlyColors.mint,
              borderRadius: BorderRadius.circular(26),
            ),
            child: const Icon(
              Icons.description_outlined,
              size: 40,
              color: FixlyColors.green,
            ),
          ),
          const SizedBox(height: 22),
          Text(
            searching ? 'No matching reports' : 'No reports yet',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: FixlyColors.ink,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            searching
                ? 'Try a different search, or clear it to see every report.'
                : 'Your dashcam and photo reports appear here.',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 15, color: FixlyColors.sub),
          ),
          const SizedBox(height: 26),
          SizedBox(
            width: double.infinity,
            height: 58,
            child: FilledButton(
              onPressed: searching ? onClearSearch : onGoHome,
              style: FilledButton.styleFrom(
                backgroundColor: FixlyColors.green,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
              child: Text(
                searching ? 'Clear search' : 'Go to home',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
