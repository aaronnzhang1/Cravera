import 'dart:async' show TimeoutException;

import 'package:geocoding/geocoding.dart' as geocoding;
import 'package:geolocator/geolocator.dart';

/// A point to search around, plus a short label to show the user.
class SearchLocation {
  final double latitude;
  final double longitude;
  final String label;

  /// For a typed place: the address the phone's map service gives for these
  /// coordinates, so a wrong match can be seen before searching there. Null
  /// for the device location, and when the phone couldn't name the spot.
  final String? matchedAddress;

  /// The street the phone named for these coordinates, when it isn't already
  /// part of [matchedAddress] (nothing with a number was typed). Shown with
  /// the match, so a street the guest didn't mean can be seen.
  final String? matchedNear;

  /// True when the guest picked this place from Google's suggestions
  /// (TASK-009a), so the sheet says who matched it. False for the phone's own
  /// map service and for the device location.
  final bool matchedByGoogle;

  /// Google's place ID, for a place picked from its suggestions or a saved
  /// address (TASK-009b): only such a place can be saved. Null otherwise.
  final String? placeId;

  const SearchLocation({
    required this.latitude,
    required this.longitude,
    required this.label,
    this.matchedAddress,
    this.matchedNear,
    this.matchedByGoogle = false,
    this.isDevice = false,
    this.placeId,
  });

  /// The label of the device's own location.
  static const deviceLabel = 'Near you';

  /// True for the device's own location, false for a typed or picked place
  /// (whatever its name: a place can be called "Near you" too).
  final bool isDevice;
}

/// The parts of an address the phone's map service returned for a spot.
typedef AddressParts = ({String? street, String? neighborhood, String? city, String? region, String? country});

/// What to call a matched spot: a short [label] for Home's chip and the
/// fuller [address] shown before the guest confirms. Null when the phone
/// gave nothing usable. Parts are used as given, only trimmed and de-duplicated.
///
/// [typed] is what the guest typed. The phone names a street for any point,
/// even the middle of a city, so the street is only used when the guest typed
/// a number (an address); a neighbourhood leads the label only when they
/// typed it. Otherwise the label is the city and the next part up, which is
/// what tells two places with one name apart ("Springfield, Illinois").
///
/// A street that is left out of [address] is returned as [near], so the
/// sheet can still show it: someone who typed a street without a number
/// must be able to see that the phone picked another one.
({String label, String address, String? near})? describeMatch(AddressParts parts, {String typed = ''}) {
  String? clean(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();
  final named = clean(parts.street);
  final street = RegExp(r'\d').hasMatch(typed) ? named : null;
  final neighborhood = clean(parts.neighborhood);
  final city = clean(parts.city);
  final region = clean(parts.region);
  final country = clean(parts.country);
  List<String> distinct(List<String?> items) {
    final out = <String>[];
    for (final item in items) {
      if (item != null && !out.any((o) => o.toLowerCase() == item.toLowerCase())) out.add(item);
    }
    return out;
  }

  final address = distinct([street, neighborhood, city, region, country]);
  if (address.isEmpty) {
    // Only a street is known: it is the name.
    return named == null ? null : (label: named, address: named, near: null);
  }
  final typedNeighborhood = neighborhood != null && typed.toLowerCase().contains(neighborhood.toLowerCase());
  final label = distinct([street ?? (typedNeighborhood ? neighborhood : null), city, region, country]).take(2).toList();
  return (
    // Never empty: with nothing above the neighbourhood, it is the name.
    label: label.isEmpty ? address.first : label.join(', '),
    address: address.join(', '),
    near: street == null ? named : null,
  );
}

/// Why the device location could not be used.
enum LocationProblem { serviceOff, denied, deniedForever, failed }

/// Either a location or the reason there isn't one.
class LocationResult {
  final SearchLocation? location;
  final LocationProblem? problem;

  const LocationResult.found(SearchLocation this.location) : problem = null;
  const LocationResult.failed(LocationProblem this.problem) : location = null;
}

/// Finds where to search: the device location, or a place the user typed.
///
/// Screens depend on this class, not on geolocator or geocoding directly,
/// so tests can pass a fake subclass.
class LocationService {
  const LocationService();

  /// The oldest and least accurate last-known fix we still call "Near you".
  /// Older or vaguer fixes could be from somewhere the user has left.
  static const maxCachedAge = Duration(minutes: 10);
  static const maxCachedAccuracyMeters = 1000.0;

  /// Whether a last-known fix is recent and precise enough to search around.
  static bool cachedFixIsUsable({required DateTime takenAt, required double accuracyMeters, required DateTime now}) =>
      now.difference(takenAt) <= maxCachedAge && accuracyMeters <= maxCachedAccuracyMeters;

  /// Asks for permission if needed, then reads the device location.
  Future<LocationResult> current() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return const LocationResult.failed(LocationProblem.serviceOff);
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.deniedForever) {
        return const LocationResult.failed(LocationProblem.deniedForever);
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.unableToDetermine) {
        return const LocationResult.failed(LocationProblem.denied);
      }
      // A single high-accuracy request uses GPS, which works even where there
      // is no network-based location (such as the Android emulator).
      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 15),
          ),
        );
      } on TimeoutException {
        // No fresh fix in time (for example indoors): use the last one the
        // phone knows, but only if it is recent and precise. Otherwise the
        // user is asked to type a place. Any other error (permission revoked,
        // location turned off) skips the cache and falls through to `failed`.
        final cached = await Geolocator.getLastKnownPosition();
        if (cached != null &&
            cachedFixIsUsable(takenAt: cached.timestamp, accuracyMeters: cached.accuracy, now: DateTime.now())) {
          position = cached;
        }
      }
      if (position == null) {
        return const LocationResult.failed(LocationProblem.failed);
      }
      return LocationResult.found(SearchLocation(
        latitude: position.latitude,
        longitude: position.longitude,
        label: SearchLocation.deviceLabel,
        isDevice: true,
      ));
    } catch (_) {
      return const LocationResult.failed(LocationProblem.failed);
    }
  }

  /// Turns a typed place or address into coordinates, or null if not found.
  /// Uses the phone's built-in geocoder, so it needs no API key.
  ///
  /// The geocoder takes its own first match, which may not be the place
  /// meant, so the same service is then asked what is at those coordinates:
  /// the answer names the spot ([SearchLocation.matchedAddress], and the
  /// label). If it can't name it, the typed words stay as the label.
  Future<SearchLocation?> lookUp(String place) async {
    final query = place.trim();
    if (query.isEmpty) return null;
    final spot = await findSpot(query);
    if (spot == null) return null;
    ({String label, String address, String? near})? match;
    try {
      final parts = await nameSpot(spot.latitude, spot.longitude).timeout(nameTimeout);
      if (parts != null) match = describeMatch(parts, typed: query);
    } catch (_) {
      // Unnamed, or too slow to name: the sheet says so and the typed words
      // stay as the label. The spot itself was found, so it can still be used.
    }
    return SearchLocation(
      latitude: spot.latitude,
      longitude: spot.longitude,
      label: match?.label ?? query,
      matchedAddress: match?.address,
      matchedNear: match?.near,
    );
  }

  /// How long the phone may take to name a found spot. After that the match
  /// is offered unnamed, so a stalled map service never leaves the sheet waiting.
  static const nameTimeout = Duration(seconds: 8);

  /// The phone's first match for [query], or null. Its own method so a test
  /// can stand in for the phone.
  Future<({double latitude, double longitude})?> findSpot(String query) async {
    try {
      final matches = await geocoding.Geocoding().locationFromAddress(query);
      if (matches.isEmpty) return null;
      return (latitude: matches.first.latitude, longitude: matches.first.longitude);
    } catch (_) {
      return null;
    }
  }

  /// What the phone calls the spot at these coordinates, or null. Its own
  /// method so a test can stand in for the phone.
  Future<AddressParts?> nameSpot(double latitude, double longitude) async {
    final marks = await geocoding.Geocoding().placemarkFromCoordinates(latitude, longitude);
    if (marks.isEmpty) return null;
    final m = marks.first;
    // Number and street name: Android's `street` is the whole address
    // line (seen on the emulator, 2026-11-29), which would repeat the
    // city, region and country.
    final number = (m.subThoroughfare ?? '').trim();
    final road = (m.thoroughfare ?? '').trim();
    return (
      street: road.isEmpty ? null : (number.isEmpty ? road : '$number $road'),
      neighborhood: m.subLocality,
      city: (m.locality ?? '').trim().isNotEmpty ? m.locality : m.subAdministrativeArea,
      region: m.administrativeArea,
      country: m.country,
    );
  }
}
