import 'package:customer/services/route_refresh_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  late RouteRefreshPolicy policy;

  const target = (lat: 18.0900, lng: -15.9800);

  bool ask(double lat, double lng, {double? tLat, double? tLng}) =>
      policy.shouldRequest(
          originLat: lat,
          originLng: lng,
          targetLat: tLat ?? target.lat,
          targetLng: tLng ?? target.lng);

  void requested(double lat, double lng, {bool success = true}) {
    policy.markRequested(
        originLat: lat,
        originLng: lng,
        targetLat: target.lat,
        targetLng: target.lng);
    policy.markCompleted(success: success);
  }

  setUp(() {
    now = DateTime(2026, 11, 25, 12);
    policy = RouteRefreshPolicy(clock: () => now);
  });

  test('first fix requests a route', () {
    expect(ask(18.0700, -15.9500), isTrue);
  });

  test('no new route while one is in flight', () {
    policy.markRequested(
        originLat: 18.07, originLng: -15.95,
        targetLat: target.lat, targetLng: target.lng);
    expect(ask(18.0800, -15.9600), isFalse);
  });

  test('ordinary location updates do not request routes', () {
    requested(18.0700, -15.9500);
    for (var i = 1; i <= 20; i++) {
      now = now.add(const Duration(seconds: 1));
      expect(ask(18.0700 + i * 0.00005, -15.9500), isFalse, reason: 'fix $i');
    }
  });

  test('moving far enough after the interval requests a new route', () {
    requested(18.0700, -15.9500);
    now = now.add(const Duration(seconds: 10));
    expect(ask(18.0730, -15.9500), isFalse, reason: 'interval not elapsed');
    now = now.add(const Duration(seconds: 25));
    expect(ask(18.0710, -15.9500), isFalse, reason: 'moved only ~110 m');
    expect(ask(18.0730, -15.9500), isTrue, reason: 'moved ~330 m');
  });

  test('a changed target requests a route immediately', () {
    requested(18.0700, -15.9500);
    now = now.add(const Duration(seconds: 2));
    expect(ask(18.0700, -15.9500, tLat: 18.1200, tLng: -15.9000), isTrue);
  });

  test('a failed request is retried after the interval without movement', () {
    requested(18.0700, -15.9500, success: false);
    now = now.add(const Duration(seconds: 5));
    expect(ask(18.0700, -15.9500), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(ask(18.0700, -15.9500), isTrue);
  });

  test('distance helper is accurate enough for the thresholds', () {
    final meters =
        RouteRefreshPolicy.distanceMeters(18.0700, -15.9500, 18.0730, -15.9500);
    expect(meters, closeTo(333.6, 2));
  });
}
