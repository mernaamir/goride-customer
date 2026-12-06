import 'dart:convert';

import 'package:customer/services/google_maps_web_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _key = 'test-direct-key';
const _proxy = MapsProxySettings(
    enabled: true, baseUrl: 'https://proxy.example.test');

class _Recorder {
  final List<http.Request> requests = [];
  http.Response Function(http.Request request) respond =
      (_) => http.Response(jsonEncode({'status': 'OK'}), 200);

  MockClient get client => MockClient((request) async {
        requests.add(request);
        return respond(request);
      });
}

GoogleMapsWebService _service(
  _Recorder recorder, {
  String apiKey = _key,
  MapsProxySettings proxy = MapsProxySettings.disabled,
  Future<String?> Function(bool forceRefresh)? idToken,
}) {
  return GoogleMapsWebService(
    client: recorder.client,
    apiKey: () => apiKey,
    proxySettings: () => proxy,
    idToken: idToken ?? (_) async => 'firebase-id-token',
    timeout: const Duration(milliseconds: 200),
  );
}

void main() {
  setUp(MapsRequestDiagnostics.reset);

  group('Place Details field list', () {
    test('requests only Basic Data fields, never all fields', () {
      final fields = PlacesFields.addressSelection.split(',').toSet();
      expect(fields,
          {'name', 'geometry', 'formatted_address', 'address_components'});
      for (final costly in [
        '*',
        'reviews',
        'rating',
        'user_ratings_total',
        'opening_hours',
        'formatted_phone_number',
        'international_phone_number',
        'website',
        'price_level',
        'editorial_summary',
        'photos',
      ]) {
        expect(fields.contains(costly), isFalse, reason: costly);
      }
    });
  });

  group('direct transport', () {
    test('details carries the field list and the session token', () async {
      final recorder = _Recorder();
      await _service(recorder).placeDetails(
          placeId: 'ChIJabc1234567', language: 'ar', sessionToken: 'tok-123');

      final uri = recorder.requests.single.url;
      expect(uri.host, 'maps.googleapis.com');
      expect(uri.path, '/maps/api/place/details/json');
      expect(uri.queryParameters['fields'], PlacesFields.addressSelection);
      expect(uri.queryParameters['sessiontoken'], 'tok-123');
      expect(uri.queryParameters['place_id'], 'ChIJabc1234567');
      expect(uri.queryParameters['key'], _key);
    });

    test('autocomplete sends the session token and a valid country only',
        () async {
      final recorder = _Recorder();
      final service = _service(recorder);
      await service.autocomplete(
          input: 'mos', language: 'ar', sessionToken: 'tok-1',
          biasLatitude: 18.07, biasLongitude: -15.95, radiusMeters: 1100000,
          countryCode: 'MR');
      await service.autocomplete(
          input: 'mos', language: 'fr', sessionToken: 'tok-1',
          countryCode: 'all');

      final first = recorder.requests[0].url.queryParameters;
      expect(first['sessiontoken'], 'tok-1');
      expect(first['components'], 'country:MR');
      expect(first['location'], '18.07,-15.95');
      expect(first['radius'], '1100000');
      expect(first.containsKey('fields'), isFalse);
      final second = recorder.requests[1].url.queryParameters;
      expect(second.containsKey('components'), isFalse);
      expect(second.containsKey('location'), isFalse);
    });

    test('missing key makes no request', () async {
      final recorder = _Recorder();
      final result = await _service(recorder, apiKey: '  ')
          .reverseGeocode(latitude: 18, longitude: -15, language: 'ar');

      expect(result, isNull);
      expect(recorder.requests, isEmpty);
      expect(MapsRequestDiagnostics.counts['geocode|direct|NO_KEY'], 1);
    });

    test('Google error statuses are returned, HTTP errors become null',
        () async {
      final recorder = _Recorder()
        ..respond = (_) =>
            http.Response(jsonEncode({'status': 'REQUEST_DENIED'}), 200);
      final denied = await _service(recorder).placeDetails(
          placeId: 'ChIJabc1234567', language: 'ar');
      expect(denied?['status'], 'REQUEST_DENIED');

      recorder.respond = (_) => http.Response('oops', 500);
      final failed = await _service(recorder).placeDetails(
          placeId: 'ChIJabc1234567', language: 'ar');
      expect(failed, isNull);
    });

    test('diagnostics never record the key or the query', () async {
      final recorder = _Recorder();
      await _service(recorder).autocomplete(
          input: 'secret street', language: 'ar', sessionToken: 'tok');
      final recorded = MapsRequestDiagnostics.counts.keys.join(' ');
      expect(recorded.contains(_key), isFalse);
      expect(recorded.contains('secret'), isFalse);
    });
  });

  group('proxy transport', () {
    test('posts to the proxy with the ID token and no key or fields',
        () async {
      final recorder = _Recorder()
        ..respond = (_) => http.Response(
            jsonEncode({
              'status': 'OK',
              'result': {'name': 'X'}
            }),
            200);
      final body = await _service(recorder, proxy: _proxy).placeDetails(
          placeId: 'ChIJabc1234567', language: 'ar', sessionToken: 'tok-9');

      final request = recorder.requests.single;
      expect(request.method, 'POST');
      expect(request.url.toString(),
          'https://proxy.example.test/api/maps/v1/places/details');
      expect(request.headers['Authorization'], 'Bearer firebase-id-token');
      final sent = jsonDecode(request.body) as Map<String, dynamic>;
      expect(sent, {
        'placeId': 'ChIJabc1234567',
        'language': 'ar',
        'sessionToken': 'tok-9'
      });
      expect(request.url.queryParameters.containsKey('key'), isFalse);
      expect(body?['result']['name'], 'X');
    });

    Future<List<http.Request>> run(http.Response Function() proxyReply,
        {Future<String?> Function(bool forceRefresh)? idToken}) async {
      final recorder = _Recorder()
        ..respond = (request) => request.url.host == 'proxy.example.test'
            ? proxyReply()
            : http.Response(jsonEncode({'status': 'OK'}), 200);
      await _service(recorder, proxy: _proxy, idToken: idToken)
          .reverseGeocode(latitude: 18, longitude: -15, language: 'ar');
      return recorder.requests;
    }

    test('falls back to direct on proxy outage or auth failure', () async {
      for (final code in [500, 502, 503, 504, 403]) {
        final requests = await run(() =>
            http.Response(jsonEncode({'status': 'X'}), code));
        expect(requests.map((r) => r.url.host).toList(),
            ['proxy.example.test', 'maps.googleapis.com'],
            reason: 'HTTP $code');
      }
    });

    test('401 retries once with a force-refreshed ID token', () async {
      final refreshes = <bool>[];
      final recorder = _Recorder()
        ..respond = (request) =>
            request.headers['Authorization'] == 'Bearer fresh-token'
                ? http.Response(jsonEncode({'status': 'OK'}), 200)
                : http.Response(jsonEncode({'status': 'UNAUTHENTICATED'}), 401);
      final body = await _service(recorder, proxy: _proxy,
          idToken: (force) async {
        refreshes.add(force);
        return force ? 'fresh-token' : 'stale-token';
      }).reverseGeocode(latitude: 18, longitude: -15, language: 'ar');

      expect(body?['status'], 'OK');
      expect(refreshes, [false, true]);
      expect(recorder.requests.map((r) => r.url.host).toList(),
          ['proxy.example.test', 'proxy.example.test']);
      expect(recorder.requests.last.headers['Authorization'],
          'Bearer fresh-token');
    });

    test('a second 401 falls back to direct without further retries',
        () async {
      final requests = await run(() => http.Response(
          jsonEncode({'status': 'UNAUTHENTICATED'}), 401));
      expect(requests.map((r) => r.url.host).toList(), [
        'proxy.example.test',
        'proxy.example.test',
        'maps.googleapis.com'
      ]);
    });

    test('a failed token refresh after 401 falls back to direct', () async {
      final requests = await run(
          () => http.Response(jsonEncode({'status': 'UNAUTHENTICATED'}), 401),
          idToken: (force) async =>
              force ? throw StateError('refresh failed') : 'stale-token');
      expect(requests.map((r) => r.url.host).toList(),
          ['proxy.example.test', 'maps.googleapis.com']);
      expect(
          MapsRequestDiagnostics.counts['geocode|proxy|NO_ID_TOKEN'], 1);
    });

    test('never retries rate-limited or invalid requests directly', () async {
      for (final code in [429, 422]) {
        final requests = await run(() =>
            http.Response(jsonEncode({'status': 'RATE_LIMITED'}), code));
        expect(requests.map((r) => r.url.host).toList(),
            ['proxy.example.test'],
            reason: 'HTTP $code');
      }
    });

    test('falls back when signed out', () async {
      final requests = await run(
          () => http.Response(jsonEncode({'status': 'OK'}), 200),
          idToken: (_) async => null);
      expect(requests.single.url.host, 'maps.googleapis.com');
    });

    test('falls back when the proxy times out', () async {
      final recorder = _Recorder();
      final service = GoogleMapsWebService(
        client: MockClient((request) async {
          recorder.requests.add(request);
          if (request.url.host == 'proxy.example.test') {
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          return http.Response(jsonEncode({'status': 'OK'}), 200);
        }),
        apiKey: () => _key,
        proxySettings: () => _proxy,
        idToken: (_) async => 'token',
        timeout: const Duration(milliseconds: 50),
      );
      final body = await service.distanceMatrix(
          originLatitude: 18, originLongitude: -15,
          destinationLatitude: 18.1, destinationLongitude: -15.1);
      expect(body?['status'], 'OK');
      expect(MapsRequestDiagnostics.counts['distance_matrix|proxy|TIMEOUT'], 1);
    });
  });

  group('Remote Config off', () {
    test('settings fall back to disabled when Remote Config is unavailable',
        () {
      final settings = MapsProxySettings.fromRemoteConfig();
      expect(settings.enabled, isFalse);
    });

    test('a disabled proxy is never contacted', () async {
      final recorder = _Recorder();
      final service = _service(recorder,
          idToken: (_) async => fail('ID token must not be requested'));
      await service.reverseGeocode(latitude: 18, longitude: -15, language: 'ar');
      await service.directionsOverviewPolyline(
          originLatitude: 1, originLongitude: 2,
          destinationLatitude: 3, destinationLongitude: 4);
      expect(recorder.requests.map((r) => r.url.host).toSet(),
          {'maps.googleapis.com'});
    });
  });

  group('directions', () {
    test('returns the overview polyline only for OK routes', () async {
      final recorder = _Recorder()
        ..respond = (_) => http.Response(
            jsonEncode({
              'status': 'OK',
              'routes': [
                {
                  'overview_polyline': {'points': '_p~iF~ps|U'}
                }
              ]
            }),
            200);
      final service = _service(recorder);
      expect(
          await service.directionsOverviewPolyline(
              originLatitude: 1, originLongitude: 2,
              destinationLatitude: 3, destinationLongitude: 4),
          '_p~iF~ps|U');
      expect(recorder.requests.single.url.queryParameters['mode'], 'driving');

      recorder.respond = (_) =>
          http.Response(jsonEncode({'status': 'ZERO_RESULTS', 'routes': []}), 200);
      expect(
          await service.directionsOverviewPolyline(
              originLatitude: 1, originLongitude: 2,
              destinationLatitude: 3, destinationLongitude: 4),
          isNull);
    });
  });

  group('PlacesAutocompleteSession', () {
    test('reuses one token until completed, then starts a new one', () {
      var issued = 0;
      final session =
          PlacesAutocompleteSession(tokenFactory: () => 'token-${++issued}');
      expect(session.isOpen, isFalse);
      expect(session.token, 'token-1');
      expect(session.token, 'token-1');
      expect(session.isOpen, isTrue);
      session.complete();
      expect(session.isOpen, isFalse);
      expect(session.token, 'token-2');
      expect(issued, 2);
    });
  });
}
