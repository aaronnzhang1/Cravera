import 'dart:math' as math;
import 'dart:ui' show Locale, PlatformDispatcher;

/// Miles or kilometres, from the phone's region (maintainer, 2026-11-29:
/// "miles or depending on country"). A setting to change it comes with
/// TASK-010; until then the region decides.
enum DistanceUnit { miles, km }

const _metersPerMile = 1609.344;

/// Regions that use miles for road distances.
const _mileRegions = {'US', 'GB', 'LR', 'MM'};

DistanceUnit unitFor(Locale locale) =>
    _mileRegions.contains(locale.countryCode?.toUpperCase()) ? DistanceUnit.miles : DistanceUnit.km;

/// The unit for this phone.
DistanceUnit get deviceUnit => unitFor(PlatformDispatcher.instance.locale);

/// A number with at most one decimal, without a trailing ".0".
String _short(double value) =>
    value == value.roundToDouble() ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

/// How far a place is: "0.4 mi" or "1.2 km" (always one decimal, so nearby
/// places can be told apart).
String formatDistance(int meters, [DistanceUnit? unit]) {
  final u = unit ?? deviceUnit;
  final value = u == DistanceUnit.miles ? meters / _metersPerMile : meters / 1000;
  return '${value.toStringAsFixed(1)} ${u == DistanceUnit.miles ? 'mi' : 'km'}';
}

/// The same, for a screen reader: "0.4 miles away".
String spokenDistance(int meters, [DistanceUnit? unit]) {
  final u = unit ?? deviceUnit;
  final value = u == DistanceUnit.miles ? meters / _metersPerMile : meters / 1000;
  return '${value.toStringAsFixed(1)} ${u == DistanceUnit.miles ? 'miles' : 'kilometres'} away';
}

/// How far a place is from where the search looked (TASK-007): "0.4 mi from
/// you" for the device's location, "0.4 mi from Union Square" for a place the
/// guest set. [from] is that place's name, or null for the device.
String distanceFrom(int meters, String? from, [DistanceUnit? unit]) =>
    '${formatDistance(meters, unit)} from ${from ?? 'you'}';

/// The same, for a screen reader: "0.4 miles from you".
String spokenDistanceFrom(int meters, String? from, [DistanceUnit? unit]) {
  final u = unit ?? deviceUnit;
  final value = u == DistanceUnit.miles ? meters / _metersPerMile : meters / 1000;
  return '${value.toStringAsFixed(1)} ${u == DistanceUnit.miles ? 'miles' : 'kilometres'} from ${from ?? 'you'}';
}

/// A search radius: "3 mi", "0.5 mi", "5 km". Radii set in miles are stored
/// as whole meters, so they're rounded back to the nearest tenth.
String formatRadius(int meters, [DistanceUnit? unit]) {
  final u = unit ?? deviceUnit;
  if (u == DistanceUnit.km) return '${_short(meters / 1000)} km';
  return '${_short((meters / _metersPerMile * 10).round() / 10)} mi';
}

/// The search distances offered in Profile, in meters (the server accepts
/// 500 to 20,000). Round numbers in the person's own unit.
List<int> radiusChoices([DistanceUnit? unit]) => (unit ?? deviceUnit) == DistanceUnit.miles
    ? const [0.5, 1, 2, 3, 5, 10].map((mi) => (mi * _metersPerMile).round()).toList()
    : const [1000, 2000, 5000, 10000];

/// Straight-line distance in metres between two points (haversine), for
/// sorting and labelling saved places; not a route.
int metersBetween(double lat1, double lng1, double lat2, double lng2) {
  const earth = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLng = rad(lng2 - lng1);
  final a = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(lat1)) * math.cos(rad(lat2)) * math.pow(math.sin(dLng / 2), 2);
  return (2 * earth * math.asin(math.min(1, math.sqrt(a)))).round();
}
