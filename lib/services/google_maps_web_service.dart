import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:customer/constant/constant.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

/// Places (Legacy) Place Details `fields` lists, one per feature. Every entry
/// is Basic Data, so a details call bills only the base "Places Details" SKU,
/// never the Contact or Atmosphere data SKUs. Never request all fields.
class PlacesFields {
  PlacesFields._();

  static const String addressSelection =
      'name,geometry,formatted_address,address_components';
}

/// One Places Autocomplete billing session. Every autocomplete request of a
/// single search reuses [token]; the Place Details call for the chosen
/// prediction must carry the same token and then [complete] the session, so
/// the next search starts a new one.
class PlacesAutocompleteSession {
  PlacesAutocompleteSession({String Function()? tokenFactory})
      : _tokenFactory = tokenFactory ?? (() => const Uuid().v4());

  final String Function() _tokenFactory;
  String? _token;

  String get token => _token ??= _tokenFactory();

  bool get isOpen => _token != null;

  void complete() => _token = null;
}

/// Where the web-service calls go. Read from Remote Config
/// (`maps_proxy_enabled`, `maps_proxy_base_url`) so moving to the GoRide
/// server proxy, and rolling back, needs no app release.
class MapsProxySettings {
  const MapsProxySettings({required this.enabled, required this.baseUrl});

  static const MapsProxySettings disabled =
      MapsProxySettings(enabled: false, baseUrl: '');

  final bool enabled;
  final String baseUrl;

  static MapsProxySettings fromRemoteConfig() {
    try {
      final config = FirebaseRemoteConfig.instance;
      final baseUrl = config
          .getString('maps_proxy_base_url')
          .trim()
          .replaceAll(RegExp(r'/+$'), '');
      final enabled =
          config.getBool('maps_proxy_enabled') && baseUrl.startsWith('https://');
      return MapsProxySettings(enabled: enabled, baseUrl: baseUrl);
    } catch (_) {
      return disabled;
    }
  }
}

/// Process-local request counters for spotting cost regressions in debug
/// builds. Records operation, transport and status only — never keys,
/// coordinates or search text.
class MapsRequestDiagnostics {
  MapsRequestDiagnostics._();

  static final Map<String, int> _counts = <String, int>{};

  static Map<String, int> get counts => Map.unmodifiable(_counts);

  static void record(String operation, String transport, String status) {
    final key = '$operation|$transport|$status';
    final count = (_counts[key] ?? 0) + 1;
    _counts[key] = count;
    if (kDebugMode) {
      log('[maps] op=$operation via=$transport status=$status n=$count');
    }
  }

  static void reset() => _counts.clear();
}

class _ProxyOutcome {
  const _ProxyOutcome(this.body,
      {this.fallBack = false, this.unauthorized = false});

  final Map<String, dynamic>? body;
  final bool fallBack;
  final bool unauthorized;
}

/// The single gateway for the Google Maps web services the app calls directly
/// (Places autocomplete/details/nearby, Geocoding, Distance Matrix,
/// Directions). Responses keep Google's JSON shape on both transports.
///
/// With the proxy enabled, requests go to the GoRide server with the user's
/// Firebase ID token and the server holds the restricted key. The direct path
/// (with the key from settings) is used when the proxy is disabled, and as a
/// fallback for proxy outages or auth failures while a direct key still
/// exists. Rate-limit and validation rejections are never retried.
class GoogleMapsWebService {
  GoogleMapsWebService({
    http.Client? client,
    String Function()? apiKey,
    MapsProxySettings Function()? proxySettings,
    Future<String?> Function(bool forceRefresh)? idToken,
    this.timeout = const Duration(seconds: 8),
  })  : _client = client ?? http.Client(),
        _apiKey = apiKey ?? (() => Constant.mapAPIKey),
        _proxySettings = proxySettings ?? MapsProxySettings.fromRemoteConfig,
        _idToken = idToken ?? _currentUserIdToken;

  static GoogleMapsWebService instance = GoogleMapsWebService();

  static const String _countryPattern = r'^[A-Za-z]{2}$';

  final http.Client _client;
  final String Function() _apiKey;
  final MapsProxySettings Function() _proxySettings;
  final Future<String?> Function(bool forceRefresh) _idToken;
  final Duration timeout;

  /// Whether any transport can currently serve a request.
  bool get isAvailable =>
      _proxySettings().enabled || _apiKey().trim().isNotEmpty;

  static Future<String?> _currentUserIdToken(bool forceRefresh) async {
    final user = FirebaseAuth.instance.currentUser;
    return user == null ? null : await user.getIdToken(forceRefresh);
  }

  Future<Map<String, dynamic>?> autocomplete({
    required String input,
    required String language,
    required String sessionToken,
    double? biasLatitude,
    double? biasLongitude,
    int? radiusMeters,
    String? countryCode,
  }) {
    final country = (countryCode ?? '').trim();
    final hasCountry = RegExp(_countryPattern).hasMatch(country);
    final hasBias = biasLatitude != null && biasLongitude != null;
    return _send(
      'autocomplete',
      proxyPath: 'places/autocomplete',
      proxyBody: {
        'input': input,
        'language': language,
        'sessionToken': sessionToken,
        if (hasBias) 'lat': biasLatitude,
        if (hasBias) 'lng': biasLongitude,
        if (hasBias && radiusMeters != null) 'radius': radiusMeters,
        if (hasCountry) 'country': country,
      },
      directPath: 'place/autocomplete/json',
      directQuery: {
        'input': input,
        'sessiontoken': sessionToken,
        'language': language,
        if (hasBias) 'location': '$biasLatitude,$biasLongitude',
        if (hasBias && radiusMeters != null) 'radius': '$radiusMeters',
        if (hasCountry) 'components': 'country:$country',
      },
    );
  }

  /// Place Details limited to [PlacesFields.addressSelection]. Pass the
  /// session token of the autocomplete search that produced [placeId].
  Future<Map<String, dynamic>?> placeDetails({
    required String placeId,
    required String language,
    String? sessionToken,
  }) {
    final hasSession = sessionToken != null && sessionToken.isNotEmpty;
    return _send(
      'details',
      proxyPath: 'places/details',
      proxyBody: {
        'placeId': placeId,
        'language': language,
        if (hasSession) 'sessionToken': sessionToken,
      },
      directPath: 'place/details/json',
      directQuery: {
        'place_id': placeId,
        'fields': PlacesFields.addressSelection,
        'language': language,
        if (hasSession) 'sessiontoken': sessionToken,
      },
    );
  }

  Future<Map<String, dynamic>?> nearbyPlaces({
    required double latitude,
    required double longitude,
    required int radiusMeters,
    required String language,
  }) {
    return _send(
      'nearby',
      proxyPath: 'places/nearby',
      proxyBody: {
        'lat': latitude,
        'lng': longitude,
        'radius': radiusMeters,
        'language': language,
      },
      directPath: 'place/nearbysearch/json',
      directQuery: {
        'location': '$latitude,$longitude',
        'radius': '$radiusMeters',
        'language': language,
      },
    );
  }

  Future<Map<String, dynamic>?> reverseGeocode({
    required double latitude,
    required double longitude,
    required String language,
  }) {
    return _send(
      'geocode',
      proxyPath: 'geocode/reverse',
      proxyBody: {'lat': latitude, 'lng': longitude, 'language': language},
      directPath: 'geocode/json',
      directQuery: {'latlng': '$latitude,$longitude', 'language': language},
    );
  }

  Future<Map<String, dynamic>?> distanceMatrix({
    required double originLatitude,
    required double originLongitude,
    required double destinationLatitude,
    required double destinationLongitude,
  }) {
    return _send(
      'distance_matrix',
      proxyPath: 'distance-matrix',
      proxyBody: _routeBody(originLatitude, originLongitude,
          destinationLatitude, destinationLongitude),
      directPath: 'distancematrix/json',
      directQuery: {
        'units': 'metric',
        'origins': '$originLatitude,$originLongitude',
        'destinations': '$destinationLatitude,$destinationLongitude',
        'mode': 'driving',
      },
    );
  }

  /// Encoded overview polyline of the first driving route, or null.
  Future<String?> directionsOverviewPolyline({
    required double originLatitude,
    required double originLongitude,
    required double destinationLatitude,
    required double destinationLongitude,
  }) async {
    final body = await _send(
      'directions',
      proxyPath: 'directions',
      proxyBody: _routeBody(originLatitude, originLongitude,
          destinationLatitude, destinationLongitude),
      directPath: 'directions/json',
      directQuery: {
        'origin': '$originLatitude,$originLongitude',
        'destination': '$destinationLatitude,$destinationLongitude',
        'mode': 'driving',
      },
    );
    if (body?['status'] != 'OK') return null;
    final routes = body?['routes'];
    if (routes is! List || routes.isEmpty || routes.first is! Map) return null;
    final points = (routes.first as Map)['overview_polyline']?['points'];
    return points is String && points.isNotEmpty ? points : null;
  }

  Map<String, Object> _routeBody(double originLatitude, double originLongitude,
          double destinationLatitude, double destinationLongitude) =>
      {
        'originLat': originLatitude,
        'originLng': originLongitude,
        'destinationLat': destinationLatitude,
        'destinationLng': destinationLongitude,
      };

  Future<Map<String, dynamic>?> _send(
    String operation, {
    required String proxyPath,
    required Map<String, Object> proxyBody,
    required String directPath,
    required Map<String, String> directQuery,
  }) async {
    final proxy = _proxySettings();
    if (proxy.enabled) {
      final outcome =
          await _viaProxy(operation, proxy.baseUrl, proxyPath, proxyBody);
      if (!outcome.fallBack) return outcome.body;
    }
    return _direct(operation, directPath, directQuery);
  }

  /// A 401 for a token the SDK still treats as fresh (device clock behind the
  /// server, revoked session) gets exactly one retry with a newly minted token.
  Future<_ProxyOutcome> _viaProxy(String operation, String baseUrl,
      String path, Map<String, Object> body) async {
    final outcome = await _proxyAttempt(operation, baseUrl, path, body,
        forceRefresh: false);
    if (!outcome.unauthorized) return outcome;
    return _proxyAttempt(operation, baseUrl, path, body, forceRefresh: true);
  }

  Future<_ProxyOutcome> _proxyAttempt(String operation, String baseUrl,
      String path, Map<String, Object> body,
      {required bool forceRefresh}) async {
    String? token;
    try {
      token = await _idToken(forceRefresh);
    } catch (_) {
      token = null;
    }
    if (token == null || token.isEmpty) {
      MapsRequestDiagnostics.record(operation, 'proxy', 'NO_ID_TOKEN');
      return const _ProxyOutcome(null, fallBack: true);
    }

    try {
      final response = await _client
          .post(
            Uri.parse('$baseUrl/api/maps/v1/$path'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
      final decoded = _decode(response.body);
      final code = response.statusCode;
      MapsRequestDiagnostics.record(
          operation, 'proxy', '${decoded?['status'] ?? 'HTTP'}:$code');
      if (code == 200 && decoded != null) return _ProxyOutcome(decoded);
      final retryDirect = code == 401 || code == 403 || code >= 500;
      return _ProxyOutcome(null,
          fallBack: retryDirect, unauthorized: code == 401);
    } on TimeoutException {
      MapsRequestDiagnostics.record(operation, 'proxy', 'TIMEOUT');
    } catch (_) {
      MapsRequestDiagnostics.record(operation, 'proxy', 'ERROR');
    }
    return const _ProxyOutcome(null, fallBack: true);
  }

  Future<Map<String, dynamic>?> _direct(
      String operation, String path, Map<String, String> query) async {
    final key = _apiKey().trim();
    if (key.isEmpty) {
      MapsRequestDiagnostics.record(operation, 'direct', 'NO_KEY');
      return null;
    }
    try {
      final response = await _client
          .get(Uri.https(
              'maps.googleapis.com', '/maps/api/$path', {...query, 'key': key}))
          .timeout(timeout);
      final decoded = response.statusCode == 200 ? _decode(response.body) : null;
      MapsRequestDiagnostics.record(operation, 'direct',
          '${decoded?['status'] ?? 'HTTP'}:${response.statusCode}');
      return decoded;
    } on TimeoutException {
      MapsRequestDiagnostics.record(operation, 'direct', 'TIMEOUT');
    } catch (_) {
      MapsRequestDiagnostics.record(operation, 'direct', 'ERROR');
    }
    return null;
  }

  static Map<String, dynamic>? _decode(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
