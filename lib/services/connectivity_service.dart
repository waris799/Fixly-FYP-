import 'package:connectivity_plus/connectivity_plus.dart';

/// True when any reported link is usable. [ConnectivityResult.none]
/// alone (or an empty list) means offline. Pure and unit tested.
///
/// Note this is link state, not proof Firestore is reachable: a
/// captive portal reports "online" while writes still fail with
/// `unavailable`, which the offline outbox handles separately.
bool isOnlineResults(List<ConnectivityResult> results) =>
    results.any((r) => r != ConnectivityResult.none);

/// Online/offline transitions, injected so tests can drive reconnect
/// without a platform plugin. Screens pumped without one (mock /
/// screenshot states) never touch the plugin.
abstract class ConnectivityService {
  /// Emits on every online<->offline transition (deduplicated).
  Stream<bool> get onlineChanges;

  Future<bool> isOnline();
}

/// Real implementation backed by connectivity_plus (Android reads
/// the active network; needs no runtime permission).
class PluginConnectivityService implements ConnectivityService {
  PluginConnectivityService({Connectivity? connectivity})
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  @override
  Stream<bool> get onlineChanges =>
      _connectivity.onConnectivityChanged.map(isOnlineResults).distinct();

  @override
  Future<bool> isOnline() async =>
      isOnlineResults(await _connectivity.checkConnectivity());
}
