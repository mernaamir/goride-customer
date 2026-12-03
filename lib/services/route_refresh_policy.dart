import 'dart:math' as math;

/// Decides when a live-tracking screen may request a new Directions route.
///
/// Driver markers update on every location fix; the paid route request repeats
/// only when the target changes, or when the driver has moved at least
/// [minDriverMovementMeters] since the last route and [minInterval] has
/// passed. A failed request is retried after [minInterval].
class RouteRefreshPolicy {
  RouteRefreshPolicy({
    this.minInterval = const Duration(seconds: 30),
    this.minDriverMovementMeters = 200,
    this.targetChangeMeters = 30,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration minInterval;
  final double minDriverMovementMeters;
  final double targetChangeMeters;
  final DateTime Function() _clock;

  ({double lat, double lng})? _origin;
  ({double lat, double lng})? _target;
  DateTime? _requestedAt;
  bool _inFlight = false;
  bool _lastFailed = false;

  bool shouldRequest({
    required double originLat,
    required double originLng,
    required double targetLat,
    required double targetLng,
  }) {
    if (_inFlight) return false;
    final origin = _origin;
    final target = _target;
    final requestedAt = _requestedAt;
    if (origin == null || target == null || requestedAt == null) return true;
    if (distanceMeters(target.lat, target.lng, targetLat, targetLng) >
        targetChangeMeters) {
      return true;
    }
    if (_clock().difference(requestedAt) < minInterval) return false;
    if (_lastFailed) return true;
    return distanceMeters(origin.lat, origin.lng, originLat, originLng) >=
        minDriverMovementMeters;
  }

  void markRequested({
    required double originLat,
    required double originLng,
    required double targetLat,
    required double targetLng,
  }) {
    _inFlight = true;
    _origin = (lat: originLat, lng: originLng);
    _target = (lat: targetLat, lng: targetLng);
    _requestedAt = _clock();
  }

  void markCompleted({required bool success}) {
    _inFlight = false;
    _lastFailed = !success;
  }

  static double distanceMeters(
      double lat1, double lng1, double lat2, double lng2) {
    const earthRadius = 6371000.0;
    double rad(double degrees) => degrees * math.pi / 180;
    final dLat = rad(lat2 - lat1);
    final dLng = rad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(lat1)) *
            math.cos(rad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return 2 * earthRadius * math.asin(math.min(1, math.sqrt(a)));
  }
}
