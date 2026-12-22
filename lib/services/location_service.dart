import 'dart:convert';
import 'dart:io';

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
    this.exactAddress,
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

  /// Exact street address (subThoroughfare + thoroughfare + area)
  /// so a field worker can find the precise place, when available.
  final String? exactAddress;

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

  /// Continuous fixes while driving (dashcam session). Fixes carry
  /// no reverse locality — geocoding every position would be slow
  /// and wasteful; call [reverseLocality] once per capture.
  /// Emits nothing (and never throws) when location is unavailable.
  Stream<GeoFix> watchFixes();

  /// Reverse-geocoded locality for one coordinate pair, or null
  /// when the geocoder has no answer / is offline. Never throws.
  Future<String?> reverseLocality(double latitude, double longitude);

  /// Exact street address for one coordinate pair. Default falls
  /// back to the locality; the real service overrides with
  /// thoroughfare-level detail.
  Future<String?> reverseAddress(double latitude, double longitude) =>
      reverseLocality(latitude, longitude);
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

  Future<bool> _permitted() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    return permission == LocationPermission.always ||
        permission == LocationPermission.whileInUse;
  }

  @override
  Stream<GeoFix> watchFixes() async* {
    try {
      if (!await _permitted()) return;
      yield* Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          // A fix every few metres while driving is plenty for
          // capture coordinates and dedup distance.
          distanceFilter: 5,
        ),
      ).map(
        (position) => GeoFix(
          latitude: position.latitude,
          longitude: position.longitude,
          accuracyM: position.accuracy,
          capturedAt: position.timestamp,
          isMocked: position.isMocked,
        ),
      );
    } catch (_) {
      // Plugin/permission failure: the session continues and
      // captures are honestly marked GPS-unavailable.
      return;
    }
  }

  @override
  Future<String?> reverseLocality(double latitude, double longitude) async {
    try {
      final marks = await geo
          .placemarkFromCoordinates(latitude, longitude)
          .timeout(geocodeTimeLimit);
      if (marks.isEmpty) return null;
      final m = marks.first;
      return localityFromPlacemarkFields(
        subLocality: m.subLocality,
        locality: m.locality,
        thoroughfare: m.thoroughfare,
        subAdministrativeArea: m.subAdministrativeArea,
        administrativeArea: m.administrativeArea,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> reverseAddress(double latitude, double longitude) async {
    String? placemarkAddress;
    bool streetKnown = false;
    try {
      final marks = await geo
          .placemarkFromCoordinates(latitude, longitude)
          .timeout(geocodeTimeLimit);
      if (marks.isNotEmpty) {
        final m = marks.first;
        streetKnown =
            (m.thoroughfare?.trim().isNotEmpty ?? false) ||
            (m.subThoroughfare?.trim().isNotEmpty ?? false);
        placemarkAddress = exactAddressFromPlacemarkFields(
          name: m.name,
          subThoroughfare: m.subThoroughfare,
          thoroughfare: m.thoroughfare,
          subLocality: m.subLocality,
          locality: m.locality,
          subAdministrativeArea: m.subAdministrativeArea,
          administrativeArea: m.administrativeArea,
          postalCode: m.postalCode,
        );
      }
    } catch (_) {}
    if (streetKnown && placemarkAddress != null) return placemarkAddress;
    // Android's geocoder returns no street for much of Sahiwal
    // (Mahad field evidence: only 'Kot Khadim Ali Shah, Sahiwal').
    // Fall back to OpenStreetMap for the road/house, and when no
    // source knows a street name, append the exact GPS pin so the
    // assigned worker can still find the precise place.
    final osmStreet = await _osmStreet(latitude, longitude);
    return exactAddressWithStreetFallback(
      placemarkAddress: placemarkAddress,
      osmStreet: osmStreet,
      latitude: latitude,
      longitude: longitude,
    );
  }

  Future<String?> _osmStreet(double latitude, double longitude) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'format': 'jsonv2',
        'lat': '$latitude',
        'lon': '$longitude',
        'zoom': '18',
        'addressdetails': '1',
        'accept-language': 'en',
      });
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 4));
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'FixlyFYP/1.0 (student final-year project)',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 4),
      );
      if (response.statusCode != 200) return null;
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 4));
      return osmStreetFromNominatimJson(body);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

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
      String? exactAddress;
      try {
        final marks = await geo
            .placemarkFromCoordinates(position.latitude, position.longitude)
            .timeout(geocodeTimeLimit);
        if (marks.isNotEmpty) {
          final m = marks.first;
          reverseLocality = localityFromPlacemarkFields(
            subLocality: m.subLocality,
            locality: m.locality,
            thoroughfare: m.thoroughfare,
            subAdministrativeArea: m.subAdministrativeArea,
            administrativeArea: m.administrativeArea,
          );
          exactAddress = exactAddressFromPlacemarkFields(
            name: m.name,
            subThoroughfare: m.subThoroughfare,
            thoroughfare: m.thoroughfare,
            subLocality: m.subLocality,
            locality: m.locality,
            subAdministrativeArea: m.subAdministrativeArea,
            administrativeArea: m.administrativeArea,
            postalCode: m.postalCode,
          );
          final streetKnown =
              (m.thoroughfare?.trim().isNotEmpty ?? false) ||
              (m.subThoroughfare?.trim().isNotEmpty ?? false);
          if (!streetKnown) {
            exactAddress = exactAddressWithStreetFallback(
              placemarkAddress: exactAddress,
              osmStreet: await _osmStreet(
                position.latitude,
                position.longitude,
              ),
              latitude: position.latitude,
              longitude: position.longitude,
            );
          }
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
        exactAddress: exactAddress,
      );
    } catch (_) {
      // Timeout, plugin error, permission race: report goes out
      // without coordinates rather than failing the submission.
      return null;
    }
  }
}

/// Reverse-geocoded locality from placemark fields, or null when
/// every field is missing.
///
/// Android placemarks report missing fields as empty/whitespace
/// strings, not only null, so blank fields must count as missing:
/// otherwise an empty-string locality suppresses the
/// thoroughfare/subAdministrativeArea/administrativeArea fallbacks
/// and the locality box stays empty on a good GPS fix. Falls back
/// through wider fields only when the narrower ones are blank,
/// trims, and de-duplicates while preserving order.
String? localityFromPlacemarkFields({
  String? subLocality,
  String? locality,
  String? thoroughfare,
  String? subAdministrativeArea,
  String? administrativeArea,
}) {
  bool blank(String? value) => value == null || value.trim().isEmpty;
  final parts = [
    subLocality,
    locality,
    if (blank(subLocality) && blank(locality)) thoroughfare,
    if (blank(locality)) subAdministrativeArea,
    if (blank(locality)) administrativeArea,
  ].where((e) => !blank(e)).map((e) => e!.trim()).toSet().toList();
  return parts.isEmpty ? null : parts.join(', ');
}

/// Exact street address from placemark fields, AREA FIRST
/// (T-25 Q1=A): area, then house/street number (subThoroughfare)
/// + street (thoroughfare), then city, so a worker can find the
/// precise place and the stored locality stays Firestore-rules
/// compatible (validRouting matches the first comma segment
/// only). Blank/duplicate fields are dropped. The placemark
/// [name] is used only when it adds detail beyond the street
/// (Android often repeats the street or a plus-code there).
String? exactAddressFromPlacemarkFields({
  String? name,
  String? subThoroughfare,
  String? thoroughfare,
  String? subLocality,
  String? locality,
  String? subAdministrativeArea,
  String? administrativeArea,
  String? postalCode,
}) {
  bool blank(String? v) => v == null || v.trim().isEmpty;
  final street = [
    if (!blank(subThoroughfare)) subThoroughfare!.trim(),
    if (!blank(thoroughfare)) thoroughfare!.trim(),
  ].join(' ');
  // Area first even when subLocality is blank: fall through
  // locality -> subAdministrativeArea -> administrativeArea for
  // the routing segment, street detail follows for the worker.
  final area = [subLocality, locality, subAdministrativeArea, administrativeArea]
      .where((e) => !blank(e))
      .map((e) => e!.trim())
      .firstOrNull;
  final parts = <String>[
    if (area != null) area,
    if (street.isNotEmpty) street,
    if (street.isEmpty && !blank(name)) name!.trim(),
    if (!blank(locality)) locality!.trim(),
    if (blank(locality) && !blank(subAdministrativeArea))
      subAdministrativeArea!.trim(),
    if (blank(locality) && !blank(administrativeArea))
      administrativeArea!.trim(),
    if (!blank(postalCode)) postalCode!.trim(),
  ];
  final seen = <String>{};
  final deduped = parts.where((e) => seen.add(e.toLowerCase())).toList();
  return deduped.isEmpty ? null : deduped.join(', ');
}


/// Street (house + road) from a Nominatim reverse-geocode JSON
/// body, or null when OSM has no named road there either.
String? osmStreetFromNominatimJson(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final address = decoded['address'];
    if (address is! Map) return null;
    String? field(String key) {
      final value = address[key];
      return value is String && value.trim().isNotEmpty
          ? value.trim()
          : null;
    }

    final road = field('road') ?? field('pedestrian') ?? field('path');
    if (road == null) return null;
    final house = field('house_number');
    return house == null ? road : '$house $road';
  } catch (_) {
    return null;
  }
}

/// Area-first exact address when the placemark has no street:
/// insert the OSM street after the area segment, or append the
/// exact GPS pin segment when no source knows a street name, so
/// the assigned worker can find the precise place either way.
/// First comma segment stays the area (Firestore routing rule).
String? exactAddressWithStreetFallback({
  required String? placemarkAddress,
  required String? osmStreet,
  required double latitude,
  required double longitude,
}) {
  final pin =
      'GPS pin ${latitude.toStringAsFixed(5)} '
      '${longitude.toStringAsFixed(5)}';
  final base = placemarkAddress?.trim() ?? '';
  if (base.isEmpty) {
    return osmStreet == null ? pin : '$osmStreet, $pin';
  }
  if (osmStreet == null || osmStreet.trim().isEmpty) {
    return '$base, $pin';
  }
  final segments = base.split(',').map((e) => e.trim()).toList();
  if (segments.any(
    (e) => e.toLowerCase() == osmStreet.trim().toLowerCase(),
  )) {
    return base;
  }
  segments.insert(1, osmStreet.trim());
  return segments.join(', ');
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
      locality: (fix.exactAddress?.trim().isNotEmpty ?? false)
          ? fix.exactAddress!.trim()
          : fix.reverseLocality!.trim(),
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
  final reverse =
      (fix?.exactAddress?.trim().isNotEmpty ?? false)
      ? fix!.exactAddress!.trim()
      : fix?.reverseLocality?.trim() ?? '';
  return (
    locality: reverse,
    verified: false,
    source: fromGallery ? 'gallery-manual' : 'citizen-text',
  );
}
