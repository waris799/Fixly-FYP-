import 'package:geocoding/geocoding.dart' as geo;
import 'package:geolocator/geolocator.dart';

/// One device GPS fix, as attached to a report document.
class GeoFix {
  const GeoFix({
    required this.latitude,
    required this.longitude,
    this.accuracyM,
    this.capturedAt,
    this.isMocked = false,
    this.reverseLocality,
  });

  final double latitude;
  final double longitude;

  /// Horizontal accuracy in metres, when the platform reports it.
  final double? accuracyM;
  final DateTime? capturedAt;

  /// Platform mock-location flag (Android fake GPS apps).
  final bool isMocked;

  /// Reverse-geocoded locality for this fix, when available.
  final String? reverseLocality;

  bool isStaleAt(DateTime now) =>
      capturedAt == null ||
      now.difference(capturedAt!).abs() > const Duration(minutes: 2);

  bool get poorAccuracy => accuracyM == null || accuracyM! > 100;

  /// Client-side routing-eligibility signal only: fresh, accurate,
  /// not mocked, geocoded. NOT authoritative anti-geospoofing —
  /// a modified client can spoof every field behind this flag.
  bool verifiedAt(DateTime now) =>
      !isMocked &&
      !isStaleAt(now) &&
      !poorAccuracy &&
      (reverseLocality?.trim().isNotEmpty ?? false);

  List<String> flagsAt(DateTime now) => [
    if (isMocked) 'mock-location',
    if (isStaleAt(now)) 'stale-gps',
    if (poorAccuracy) 'poor-accuracy',
  ];

  String get label {
    final base =
        '${latitude.toStringAsFixed(4)}, ${longitude.toStringAsFixed(4)}';
    return accuracyM == null ? base : '$base · GPS ±${accuracyM!.round()} m';
  }
}

/// Location access the screens depend on.
///
/// Screens take an optional [LocationService]; the real app injects
/// [GeolocatorLocationService] from `main()`, tests inject a fake, so
/// widget tests never touch the platform GPS.
abstract class LocationService {
  /// Best-effort current fix, or null when location services are
  /// off, permission is denied, or no fix arrives in time. Never
  /// throws: a report without coordinates is still submittable, the
  /// citizen-editable locality text carries the location.
  Future<GeoFix?> currentFix();
}

/// Real implementation backed by the geolocator plugin.
class GeolocatorLocationService implements LocationService {
  const GeolocatorLocationService({
    this.timeLimit = const Duration(seconds: 8),
    this.geocodeTimeLimit = const Duration(seconds: 5),
  });

  final Duration timeLimit;

  /// Bounded reverse-geocode wait: a stalled geocoder must not hold
  /// submission; on timeout locality falls back to citizen text.
  final Duration geocodeTimeLimit;

  @override
  Future<GeoFix?> currentFix() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission != LocationPermission.always &&
          permission != LocationPermission.whileInUse) {
        return null;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeLimit,
        ),
      );
      String? reverseLocality;
      try {
        final marks = await geo
            .placemarkFromCoordinates(position.latitude, position.longitude)
            .timeout(geocodeTimeLimit);
        if (marks.isNotEmpty) {
          final m = marks.first;
          // Fall back through wider placemark fields: some areas
          // return no subLocality/locality, which left the locality
          // box empty even with a good GPS fix.
          final parts =
              [
                    m.subLocality,
                    m.locality,
                    if (m.subLocality == null && m.locality == null)
                      m.thoroughfare,
                    if (m.locality == null) m.subAdministrativeArea,
                    if (m.locality == null) m.administrativeArea,
                  ]
                  .where((e) => e != null && e.trim().isNotEmpty)
                  .map((e) => e!.trim())
                  .toSet()
                  .toList();
          if (parts.isNotEmpty) reverseLocality = parts.join(', ');
        }
      } catch (_) {
        // Geocoder unavailable/offline: locality stays citizen text.
      }
      return GeoFix(
        latitude: position.latitude,
        longitude: position.longitude,
        accuracyM: position.accuracy,
        capturedAt: position.timestamp,
        isMocked: position.isMocked,
        reverseLocality: reverseLocality,
      );
    } catch (_) {
      // Timeout, plugin error, permission race: report goes out
      // without coordinates rather than failing the submission.
      return null;
    }
  }
}

/// Locality used for routing + its trust state.
///
/// Gallery photos: current GPS is submission-time, not capture-time,
/// so it never verifies the photo location — citizen locality text
/// is required and routing locality is unverified. Camera/manual:
/// a verified fix routes by reverse-geocoded locality; otherwise
/// citizen text is used and flagged unverified.
({String locality, bool verified, String source}) resolveLocality({
  required String citizenLocality,
  required GeoFix? fix,
  required bool fromGallery,
  required DateTime now,
}) {
  if (!fromGallery && fix != null && fix.verifiedAt(now)) {
    return (
      locality: fix.reverseLocality!.trim(),
      verified: true,
      source: 'gps-reverse-geocode',
    );
  }
  final citizen = citizenLocality.trim();
  if (citizen.isNotEmpty) {
    return (
      locality: citizen,
      verified: false,
      source: fromGallery ? 'gallery-manual' : 'citizen-text',
    );
  }
  // Empty textbox fallback: a reverse-geocoded locality is still
  // better than blocking submission with "Enter the locality" when
  // GPS already knows the area but the fix is stale/poor/mocked (or
  // the citizen cleared the auto-filled box). Flagged unverified;
  // source stays citizen-text/gallery-manual because rules only
  // allow gps-reverse-geocode when verified.
  final reverse = fix?.reverseLocality?.trim() ?? '';
  return (
    locality: reverse,
    verified: false,
    source: fromGallery ? 'gallery-manual' : 'citizen-text',
  );
}
