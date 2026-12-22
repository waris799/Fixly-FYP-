import 'package:flutter_test/flutter_test.dart';
import 'package:fixly/services/location_service.dart';

void main() {
  final now = DateTime(2026, 12, 21, 17);
  GeoFix fix({bool mocked = false, double acc = 12, DateTime? at}) => GeoFix(
    latitude: 31.48,
    longitude: 74.32,
    accuracyM: acc,
    capturedAt: at ?? now,
    isMocked: mocked,
    reverseLocality: 'Model Town, Lahore',
  );
  test('verified fix routes by reverse locality', () {
    final r = resolveLocality(
      citizenLocality: 'Elsewhere',
      fix: fix(),
      fromGallery: false,
      now: now,
    );
    expect(r.locality, 'Model Town, Lahore');
    expect(r.verified, isTrue);
  });
  test('mocked/stale/poor fixes are flagged, unverified', () {
    expect(fix(mocked: true).flagsAt(now), contains('mock-location'));
    expect(
      fix(at: now.subtract(const Duration(minutes: 5))).flagsAt(now),
      contains('stale-gps'),
    );
    expect(fix(acc: 500).flagsAt(now), contains('poor-accuracy'));
    final r = resolveLocality(
      citizenLocality: 'Johar Town',
      fix: fix(mocked: true),
      fromGallery: false,
      now: now,
    );
    expect(r.verified, isFalse);
    expect(r.locality, 'Johar Town');
  });
  test('empty textbox falls back to reverse locality, unverified', () {
    // Poor-accuracy fix: not verified, but its reverse locality must
    // still be used instead of resolving to '' and blocking submit.
    final r = resolveLocality(
      citizenLocality: '  ',
      fix: fix(acc: 500),
      fromGallery: false,
      now: now,
    );
    expect(r.locality, 'Model Town, Lahore');
    expect(r.verified, isFalse);
    expect(r.source, 'citizen-text');
    final g = resolveLocality(
      citizenLocality: '',
      fix: fix(),
      fromGallery: true,
      now: now,
    );
    expect(g.locality, 'Model Town, Lahore');
    expect(g.verified, isFalse);
    expect(g.source, 'gallery-manual');
    final none = resolveLocality(
      citizenLocality: '',
      fix: null,
      fromGallery: false,
      now: now,
    );
    expect(none.locality, '');
  });
  test('gallery never verifies from submission GPS', () {
    final r = resolveLocality(
      citizenLocality: 'Johar Town',
      fix: fix(),
      fromGallery: true,
      now: now,
    );
    expect(r.verified, isFalse);
    expect(r.source, 'gallery-manual');
    expect(r.locality, 'Johar Town');
  });

  group('localityFromPlacemarkFields blank-string fallbacks', () {
    test('value fields win, trimmed and de-duplicated', () {
      expect(
        localityFromPlacemarkFields(
          subLocality: ' Model Town ',
          locality: 'Lahore',
          thoroughfare: 'Ignored Road',
          subAdministrativeArea: 'Ignored District',
          administrativeArea: 'Punjab',
        ),
        'Model Town, Lahore',
      );
      expect(
        localityFromPlacemarkFields(subLocality: 'Lahore', locality: 'Lahore'),
        'Lahore',
      );
    });
    test('empty-string locality does not suppress wider fallbacks', () {
      expect(
        localityFromPlacemarkFields(
          subLocality: '',
          locality: '',
          thoroughfare: 'Main Boulevard',
          subAdministrativeArea: 'Lahore District',
          administrativeArea: 'Punjab',
        ),
        'Main Boulevard, Lahore District, Punjab',
      );
    });
    test('whitespace fields count as missing', () {
      expect(
        localityFromPlacemarkFields(
          subLocality: '  ',
          locality: '\t',
          thoroughfare: ' ',
          subAdministrativeArea: 'Lahore District',
          administrativeArea: null,
        ),
        'Lahore District',
      );
      expect(
        localityFromPlacemarkFields(
          subLocality: null,
          locality: ' ',
          subAdministrativeArea: '',
          administrativeArea: 'Punjab',
        ),
        'Punjab',
      );
    });
    test('blank subLocality keeps a real locality, no wider fields', () {
      expect(
        localityFromPlacemarkFields(
          subLocality: '',
          locality: 'Lahore',
          thoroughfare: 'Ignored Road',
          subAdministrativeArea: 'Ignored District',
          administrativeArea: 'Punjab',
        ),
        'Lahore',
      );
    });
    test('all null/blank fields resolve to null', () {
      expect(localityFromPlacemarkFields(), isNull);
      expect(
        localityFromPlacemarkFields(
          subLocality: '',
          locality: ' ',
          thoroughfare: null,
          subAdministrativeArea: '',
          administrativeArea: '  ',
        ),
        isNull,
      );
    });
  });

  group('exact street address', () {
    test('area first, then subThoroughfare + thoroughfare, then city', () {
      expect(
        exactAddressFromPlacemarkFields(
          subThoroughfare: '12',
          thoroughfare: 'Main Boulevard',
          subLocality: 'Model Town',
          locality: 'Lahore',
          postalCode: '54700',
        ),
        'Model Town, 12 Main Boulevard, Lahore, 54700',
      );
    });
    test('blank street falls back to name, duplicates dropped', () {
      expect(
        exactAddressFromPlacemarkFields(
          name: 'Main Boulevard',
          subThoroughfare: ' ',
          thoroughfare: '',
          subLocality: 'Model Town',
          locality: 'Model Town',
        ),
        'Model Town, Main Boulevard',
      );
      expect(exactAddressFromPlacemarkFields(), isNull);
    });
    test('blank subLocality still puts city area before street', () {
      expect(
        exactAddressFromPlacemarkFields(
          subThoroughfare: '10',
          thoroughfare: 'Street 10',
          subLocality: '  ',
          locality: 'Sahiwal',
          subAdministrativeArea: 'Sahiwal District',
        ),
        'Sahiwal, 10 Street 10',
      );
    });
    test('verified fix locality is exact address', () {
      final r = resolveLocality(
        citizenLocality: '',
        fix: GeoFix(
          latitude: 31.48,
          longitude: 74.32,
          accuracyM: 8,
          capturedAt: now,
          reverseLocality: 'Model Town, Lahore',
          exactAddress: 'Model Town, 12 Main Boulevard, Lahore',
        ),
        fromGallery: false,
        now: now,
      );
      expect(r.locality, 'Model Town, 12 Main Boulevard, Lahore');
      expect(r.verified, isTrue);
    });
  });
  group('street fallback (Sahiwal field evidence)', () {
    test('OSM road inserted after area segment', () {
      expect(
        exactAddressWithStreetFallback(
          placemarkAddress: 'Kot Khadim Ali Shah, Sahiwal',
          osmStreet: '10 Street 10',
          latitude: 30.6852,
          longitude: 73.1053,
        ),
        'Kot Khadim Ali Shah, 10 Street 10, Sahiwal',
      );
    });
    test('no street anywhere appends exact GPS pin', () {
      expect(
        exactAddressWithStreetFallback(
          placemarkAddress: 'Kot Khadim Ali Shah, Sahiwal',
          osmStreet: null,
          latitude: 30.6852,
          longitude: 73.1053,
        ),
        'Kot Khadim Ali Shah, Sahiwal, GPS pin 30.68520 73.10530',
      );
    });
    test('nominatim json street parse, unnamed road null', () {
      expect(
        osmStreetFromNominatimJson(
          '{"address":{"house_number":"10","road":"Street 10",'
          '"city":"Sahiwal"}}',
        ),
        '10 Street 10',
      );
      expect(
        osmStreetFromNominatimJson('{"address":{"city":"Sahiwal"}}'),
        isNull,
      );
      expect(osmStreetFromNominatimJson('not json'), isNull);
    });
  });
}
