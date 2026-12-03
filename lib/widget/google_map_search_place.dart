import 'dart:async';
import 'dart:developer';
import 'package:customer/constant/constant.dart';
import 'package:customer/constant/show_toast_dialog.dart';
import 'package:customer/model/place_picker_model.dart';
import 'package:customer/services/debounced_latest_search.dart';
import 'package:customer/services/google_maps_web_service.dart';
import 'package:customer/services/location_resolver.dart';
import 'package:customer/themes/app_colors.dart';
import 'package:customer/utils/DarkThemeProvider.dart';
import 'package:customer/utils/address_formatter.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:provider/provider.dart';

class GoogleMapSearchPlacesApi extends StatefulWidget {
  const GoogleMapSearchPlacesApi({super.key});

  @override
  GoogleMapSearchPlacesApiState createState() =>
      GoogleMapSearchPlacesApiState();
}

class GoogleMapSearchPlacesApiState extends State<GoogleMapSearchPlacesApi> {
  static const LatLng _fallbackLatLng = LatLng(18.0735, -15.9582); // Nouakchott

  // Mauritania bounding box — constrains the map camera and search bias
  static final LatLngBounds _mauritaniaBounds = LatLngBounds(
    southwest: const LatLng(14.75, -17.10),
    northeast: const LatLng(27.30, -4.75),
  );
  // Center of Mauritania (used as search bias when GPS is unavailable)
  static const LatLng _mauritaniaCenter = LatLng(20.25, -10.95);

  final _searchController = TextEditingController();
  final _focusNode = FocusNode();
  final Completer<GoogleMapController> _mapCompleter = Completer();
  final PlacesAutocompleteSession _placesSession = PlacesAutocompleteSession();

  late final DebouncedLatestSearch<List<dynamic>> _search =
      DebouncedLatestSearch<List<dynamic>>(
    search: _fetchSuggestions,
    onStarted: () {
      if (mounted) setState(() => _isSearching = true);
    },
    onResult: (_, merged) {
      if (!mounted) return;
      setState(() {
        _suggestions = merged;
        _isSearching = false;
      });
    },
    onCleared: () {
      if (!mounted) return;
      setState(() {
        _suggestions = [];
        _isSearching = false;
      });
    },
  );
  Timer? _geocodeDebounce;

  // Latest-request-wins for reverse geocoding: a result is applied only if no
  // newer pin position was requested after it.
  int _geocodeGeneration = 0;
  bool _isSelectingPlace = false;
  bool _ignoreTextChange = false;
  String _lastSearchText = '';
  LatLng? _skipIdleGeocodeAt;

  List<dynamic> _suggestions = [];
  bool _isSearching = false;
  bool _isResolvingAddress = false;
  bool _showSuggestions = false;

  LatLng? _pinLatLng;
  ResolvedAddress _resolved = ResolvedAddress.empty;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    _focusNode.addListener(() {
      if (_focusNode.hasFocus) setState(() => _showSuggestions = true);
    });
    final loc = Constant.currentLocation;
    _pinLatLng =
        loc != null ? LatLng(loc.latitude, loc.longitude) : _fallbackLatLng;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reverseGeocode(_pinLatLng!);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _geocodeDebounce?.cancel();
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // The controller also notifies on cursor/selection changes (e.g. tapping
  // the field); only an edited text may start a search.
  void _onSearchChanged() {
    if (_ignoreTextChange) return;
    final text = _searchController.text;
    if (text == _lastSearchText) return;
    _lastSearchText = text;
    _search.queryChanged(text);
  }

  void _setSearchTextSilently(String text) {
    _ignoreTextChange = true;
    try {
      _searchController.text = text;
      _lastSearchText = text;
    } finally {
      _ignoreTextChange = false;
    }
  }

  // ── Dual-language parallel search (Arabic + French) ──────────────────────
  // Mauritania uses both Arabic and French for business names. Searching in
  // both languages in parallel and merging results maximises place coverage.
  Future<List<dynamic>> _fetchSuggestions(String input) async {
    final results = await Future.wait([
      _fetchFromLanguage(input, 'ar'),
      _fetchFromLanguage(input, 'fr'),
    ]);

    // Merge Arabic + French results, deduplicating by place_id.
    // Arabic results come first so their display name wins on duplicates.
    final seen = <String>{};
    final merged = <dynamic>[];
    for (final list in results) {
      for (final p in list) {
        final id = (p['place_id'] ?? '').toString();
        if (id.isNotEmpty && seen.add(id)) merged.add(p);
      }
    }
    return merged;
  }

  Future<List<dynamic>> _fetchFromLanguage(String input, String lang) async {
    try {
      // Bias by GPS location if available, otherwise use Mauritania's center.
      // radius=1100000 covers the full country so all cities/streets are found.
      final data = await GoogleMapsWebService.instance.autocomplete(
        input: input,
        language: lang,
        sessionToken: _placesSession.token,
        biasLatitude:
            Constant.currentLocation?.latitude ?? _mauritaniaCenter.latitude,
        biasLongitude:
            Constant.currentLocation?.longitude ?? _mauritaniaCenter.longitude,
        radiusMeters: 1100000,
        countryCode: Constant.regionCode,
      );
      if (data != null &&
          (data['status'] == 'OK' || data['status'] == 'ZERO_RESULTS')) {
        return (data['predictions'] as List?) ?? [];
      }
    } catch (e) {
      log('[$lang] fetch error: $e');
    }
    return [];
  }

  Future<void> _selectSuggestion(dynamic prediction) async {
    final placeId = (prediction['place_id'] ?? '').toString();
    if (_isSelectingPlace || placeId.isEmpty) return;
    _isSelectingPlace = true;
    _search.cancel();
    FocusScope.of(context).unfocus();
    setState(() {
      _showSuggestions = false;
      _isSearching = false;
      _isResolvingAddress = true;
    });
    try {
      // Same session token as the autocomplete requests: this call ends the
      // session, so those requests are billed as part of it.
      final body = await GoogleMapsWebService.instance.placeDetails(
        placeId: placeId,
        language: 'ar',
        sessionToken: _placesSession.token,
      );
      _placesSession.complete();
      if (!mounted) return;
      if (body != null && body['status'] == 'OK') {
        final result = body['result'];
        final loc = result?['geometry']?['location'];
        if (loc?['lat'] != null && loc?['lng'] != null) {
          final lat = (loc['lat'] as num).toDouble();
          final lng = (loc['lng'] as num).toDouble();
          final components = (result['address_components'] as List? ?? [])
              .map((c) => AddressComponents.fromJson(c))
              .toList();

          // Preserve business/place name — it lives in result['name'], never
          // in address_components, and it is the line the driver navigates by.
          final placeName = (result['name'] ?? '').toString().trim();
          final shortAddr = AddressFormatter.formatFromComponents(
            components,
            fallback: (result['formatted_address'] ?? '').toString(),
          );
          final resolved = placeName.isNotEmpty
              ? ResolvedAddress(
                  title: placeName,
                  subtitle: shortAddr == placeName ? '' : shortAddr,
                  components: components,
                )
              : ResolvedAddress(
                  title: shortAddr.isNotEmpty
                      ? shortAddr.split('، ').first
                      : (result['formatted_address'] ?? '').toString(),
                  subtitle: shortAddr.contains('، ')
                      ? shortAddr.split('، ').skip(1).join('، ')
                      : '',
                  components: components,
                );

          // The details result already names this point; skip the reverse
          // geocode the camera move below would otherwise trigger.
          _skipIdleGeocodeAt = LatLng(lat, lng);
          _geocodeDebounce?.cancel();
          _geocodeGeneration++;
          setState(() {
            _pinLatLng = LatLng(lat, lng);
            _resolved = resolved;
            _setSearchTextSilently(resolved.display);
            _suggestions = [];
          });
          await _animateTo(LatLng(lat, lng));
        }
      }
    } catch (e) {
      log('Place details error: $e');
    } finally {
      _isSelectingPlace = false;
    }
    if (mounted) setState(() => _isResolvingAddress = false);
  }

  /// Resolves the dropped pin through [LocationResolver] — the same
  /// venue + street + neighbourhood pipeline the home screen uses for the
  /// rider's GPS pickup, so a picked point and a detected one read alike.
  Future<void> _reverseGeocode(LatLng latLng) async {
    final skipAt = _skipIdleGeocodeAt;
    if (skipAt != null) {
      _skipIdleGeocodeAt = null;
      if (Geolocator.distanceBetween(skipAt.latitude, skipAt.longitude,
              latLng.latitude, latLng.longitude) <
          3) {
        return;
      }
    }
    _geocodeDebounce?.cancel();
    final generation = ++_geocodeGeneration;
    _geocodeDebounce = Timer(const Duration(milliseconds: 600), () async {
      if (!mounted || generation != _geocodeGeneration) return;
      setState(() => _isResolvingAddress = true);
      try {
        final resolved =
            await LocationResolver.resolve(latLng.latitude, latLng.longitude);
        if (!mounted || generation != _geocodeGeneration) return;
        setState(() => _resolved = resolved);
      } catch (e) {
        log('Reverse geocode error: $e');
        if (!mounted || generation != _geocodeGeneration) return;
        setState(() => _resolved =
            ResolvedAddress.fromCoordinates(latLng.latitude, latLng.longitude));
      } finally {
        if (mounted && generation == _geocodeGeneration) {
          setState(() => _isResolvingAddress = false);
        }
      }
    });
  }

  Future<void> _animateTo(LatLng target) async {
    final controller = await _mapCompleter.future;
    await controller.animateCamera(
      CameraUpdate.newCameraPosition(CameraPosition(target: target, zoom: 16)),
    );
  }

  Future<void> _useMyLocation() async {
    final loc = Constant.currentLocation;
    if (loc == null) {
      ShowToastDialog.showToast('Current location not available'.tr);
      return;
    }
    final target = LatLng(loc.latitude, loc.longitude);
    _skipIdleGeocodeAt = null;
    setState(() => _pinLatLng = target);
    await _animateTo(target);
    if (mounted) _reverseGeocode(target);
  }

  void _confirm() {
    if (_pinLatLng == null || _resolved.isEmpty) return;
    final details = PlaceDetailsModel(
      status: 'OK',
      result: Result(
        // name/vicinity carry the two-line shape to the caller; the joined
        // form stays in formattedAddress for anything still reading it.
        name: _resolved.title,
        vicinity: _resolved.subtitle,
        formattedAddress: _resolved.display,
        addressComponents: _resolved.components,
        types: const [],
        geometry: Geometry(
          location:
              Location(lat: _pinLatLng!.latitude, lng: _pinLatLng!.longitude),
        ),
      ),
    );
    Get.back(result: details);
  }

  // ── Place type → icon / colour mapping ───────────────────────────────────
  static IconData _iconForTypes(dynamic types) {
    final t = (types as List?)?.cast<String>() ?? <String>[];
    if (t.any((x) => x == 'restaurant' || x == 'food')) return Icons.restaurant;
    if (t.contains('cafe')) return Icons.coffee;
    if (t.any((x) =>
        x == 'grocery_or_supermarket' ||
        x == 'supermarket' ||
        x == 'convenience_store')) {
      return Icons.shopping_basket;
    }
    if (t.any((x) => x == 'store' || x == 'shopping_mall')) return Icons.store;
    if (t.any((x) => x == 'hospital' || x == 'pharmacy')) {
      return Icons.local_hospital;
    }
    if (t.any((x) => x == 'school' || x == 'university')) return Icons.school;
    if (t.any((x) => x == 'bank' || x == 'atm')) return Icons.account_balance;
    if (t.contains('gas_station')) return Icons.local_gas_station;
    if (t.any((x) => x == 'lodging' || x == 'hotel')) return Icons.hotel;
    if (t.any((x) => x == 'mosque' || x == 'place_of_worship')) {
      return Icons.account_balance;
    }
    if (t.any((x) => x == 'locality' || x == 'administrative_area_level_1')) {
      return Icons.location_city;
    }
    if (t.any((x) => x == 'route' || x == 'street_address')) {
      return Icons.alt_route;
    }
    return Icons.location_on;
  }

  static Color _colorForTypes(dynamic types) {
    final t = (types as List?)?.cast<String>() ?? <String>[];
    if (t.any((x) => x == 'restaurant' || x == 'food')) return Colors.orange;
    if (t.contains('cafe')) return const Color(0xFF795548);
    if (t.any((x) =>
        x == 'grocery_or_supermarket' ||
        x == 'supermarket' ||
        x == 'convenience_store')) {
      return Colors.green;
    }
    if (t.any((x) => x == 'hospital' || x == 'pharmacy')) return Colors.red;
    if (t.any((x) => x == 'school' || x == 'university')) return Colors.blue;
    if (t.any((x) => x == 'bank' || x == 'atm')) return Colors.indigo;
    if (t.contains('gas_station')) return Colors.deepPurple;
    if (t.any((x) => x == 'lodging' || x == 'hotel')) return Colors.teal;
    return AppColors.darkModePrimary;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Provider.of<DarkThemeProvider>(context).getThem();
    final initialPosition = _pinLatLng ?? _fallbackLatLng;
    final canConfirm = _resolved.isNotEmpty && !_isResolvingAddress;

    return Scaffold(
      backgroundColor: isDark ? AppColors.darkBackground : AppColors.background,
      body: Stack(
        children: [
          GoogleMap(
            initialCameraPosition:
                CameraPosition(target: initialPosition, zoom: 15),
            myLocationEnabled: false,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            compassEnabled: false,
            mapToolbarEnabled: false,
            cameraTargetBounds: CameraTargetBounds(_mauritaniaBounds),
            minMaxZoomPreference: const MinMaxZoomPreference(5, 20),
            onMapCreated: (c) {
              if (!_mapCompleter.isCompleted) _mapCompleter.complete(c);
            },
            onCameraMove: (pos) => _pinLatLng = pos.target,
            onCameraIdle: () {
              if (_pinLatLng != null) _reverseGeocode(_pinLatLng!);
            },
          ),
          _buildCenterPin(),
          _buildSearchCard(isDark),
          _buildLocateMeButton(isDark),
          _buildBottomCard(isDark, canConfirm),
        ],
      ),
    );
  }

  Widget _buildCenterPin() {
    return const IgnorePointer(
      child: Center(
        child: Padding(
          padding: EdgeInsets.only(bottom: 36),
          child: Icon(Icons.location_pin,
              color: AppColors.darkModePrimary,
              size: 48,
              shadows: [
                Shadow(
                    color: Colors.black38, blurRadius: 6, offset: Offset(0, 2)),
              ]),
        ),
      ),
    );
  }

  Widget _buildSearchCard(bool isDark) {
    final cardColor = isDark ? AppColors.darkTextField : Colors.white;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Column(
          children: [
            // ── Search bar ──────────────────────────────────────────────────
            Material(
              color: cardColor,
              elevation: 6,
              shadowColor: Colors.black26,
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(Icons.arrow_back,
                          color: isDark ? Colors.white : Colors.black87),
                      onPressed: () => Get.back(),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _searchController,
                        focusNode: _focusNode,
                        textDirection: TextDirection.rtl,
                        style: GoogleFonts.poppins(
                          fontSize: 14,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          hintText: 'Search your location'.tr,
                          hintStyle: GoogleFonts.poppins(
                              color: Colors.grey[500], fontSize: 14),
                        ),
                      ),
                    ),
                    if (_isSearching)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 12),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: AppColors.darkModePrimary),
                        ),
                      )
                    else if (_searchController.text.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.close,
                            color: Colors.grey, size: 20),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {
                            _suggestions = [];
                            _isSearching = false;
                          });
                        },
                      ),
                  ],
                ),
              ),
            ),

            // ── Suggestions list ─────────────────────────────────────────────
            if (_showSuggestions && _suggestions.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 6),
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.45),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: _suggestions.length,
                  separatorBuilder: (_, __) => Divider(
                      height: 1, color: Colors.grey.withValues(alpha: 0.15)),
                  itemBuilder: (context, i) {
                    final p = _suggestions[i];
                    final types = p['types'];
                    final main = p['structured_formatting']?['main_text'] ?? '';
                    final secondary =
                        p['structured_formatting']?['secondary_text'] ?? '';
                    final icon = _iconForTypes(types);
                    final color = _colorForTypes(types);

                    return ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 2),
                      leading: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(icon, size: 18, color: color),
                      ),
                      title: Text(
                        main.isNotEmpty
                            ? main
                            : (p['description'] ?? '').toString(),
                        style: GoogleFonts.poppins(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: secondary.isNotEmpty
                          ? Text(secondary,
                              style: TextStyle(
                                  color: Colors.grey[600], fontSize: 11),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis)
                          : null,
                      onTap: () => _selectSuggestion(p),
                    );
                  },
                ),
              ),

            // ── Empty state ──────────────────────────────────────────────────
            if (_showSuggestions &&
                _suggestions.isEmpty &&
                !_isSearching &&
                _searchController.text.trim().length >= 2)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, size: 18, color: Colors.grey[500]),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'لم يُعثر على النتائج — حرّك الدبوس على الخريطة لاختيار الموقع يدوياً',
                        style: GoogleFonts.poppins(
                          fontSize: 12,
                          color: Colors.grey[600],
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocateMeButton(bool isDark) {
    return Positioned(
      right: 16,
      bottom: 200,
      child: Material(
        color: isDark ? AppColors.darkTextField : Colors.white,
        elevation: 4,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: _useMyLocation,
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: Icon(Icons.my_location,
                color: AppColors.darkModePrimary, size: 24),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomCard(bool isDark, bool canConfirm) {
    final cardColor = isDark ? AppColors.darkBackground : Colors.white;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.10),
              blurRadius: 16,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.darkTextField
                      : Colors.grey.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.place_outlined,
                        color: AppColors.darkModePrimary, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _isResolvingAddress
                          ? Text('Resolving address...'.tr,
                              style: GoogleFonts.poppins(
                                  fontSize: 13, color: Colors.grey[600]))
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _resolved.isEmpty
                                      ? 'Move the map to pick a location'.tr
                                      : _resolved.title,
                                  style: GoogleFonts.poppins(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color:
                                        isDark ? Colors.white : Colors.black87,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (_resolved.subtitle.isNotEmpty)
                                  Text(
                                    _resolved.subtitle,
                                    style: GoogleFonts.poppins(
                                      fontSize: 12,
                                      color: isDark
                                          ? Colors.grey[400]
                                          : Colors.grey[700],
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 50,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: canConfirm
                        ? AppColors.darkModePrimary
                        : Colors.grey.shade400,
                    foregroundColor: Colors.white,
                    elevation: canConfirm ? 2 : 0,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: canConfirm ? _confirm : null,
                  child: Text(
                    'Confirm Location'.tr,
                    style: GoogleFonts.poppins(
                        fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}
