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
}
