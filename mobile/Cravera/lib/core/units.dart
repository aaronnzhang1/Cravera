import 'dart:math' as math;
import 'dart:ui' show Locale, PlatformDispatcher;

/// Miles or kilometres: the person's own choice on their profile (TASK-010),
/// else the phone's region (maintainer, 2026-11-29: "miles or depending on
/// country").
enum DistanceUnit {
  miles('miles'),
  km('km');

  const DistanceUnit(this.column);

  /// The value stored in `profiles.distance_unit`.
  final String column;

  static DistanceUnit? fromColumn(Object? v) => switch (v) {
        'miles' => DistanceUnit.miles,
        'km' => DistanceUnit.km,
        _ => null,
      };
}

const _metersPerMile = 1609.344;

/// Regions that use miles for road distances.
const _mileRegions = {'US', 'GB', 'LR', 'MM'};

DistanceUnit unitFor(Locale locale) =>
    _mileRegions.contains(locale.countryCode?.toUpperCase()) ? DistanceUnit.miles : DistanceUnit.km;

/// The signed-in person's own choice (TASK-010), set by the session from
/// their profile; null for guests, signed out, or no choice made.
DistanceUnit? chosenUnit;

/// The unit in use: the person's choice, else the phone's region.
DistanceUnit get deviceUnit => chosenUnit ?? unitFor(PlatformDispatcher.instance.locale);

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

/// The longest search distance the server accepts, in meters: Google's own
/// limit for a search area (maintainer, 2026-12-01: "Up to 30 mi / 50 km").
const maxRadiusMeters = 50000;

/// The stops of Profile's distance slider, in meters (the server accepts 500
/// to [maxRadiusMeters]). Round numbers in the person's own unit.
List<int> radiusChoices([DistanceUnit? unit]) => (unit ?? deviceUnit) == DistanceUnit.miles
    ? const [0.5, 1, 2, 3, 5, 8, 10, 15, 20, 25, 30].map((mi) => (mi * _metersPerMile).round()).toList()
    : const [1000, 2000, 3000, 5000, 8000, 10000, 15000, 20000, 30000, 40000, 50000];

/// The slider's presets: "Walking distance" and "Short drive".
int walkingRadius([DistanceUnit? unit]) => (unit ?? deviceUnit) == DistanceUnit.miles ? (0.5 * _metersPerMile).round() : 1000;
int shortDriveRadius([DistanceUnit? unit]) => (unit ?? deviceUnit) == DistanceUnit.miles ? (5 * _metersPerMile).round() : 8000;

/// The stop nearest [meters] (a distance saved in the other unit, or before
/// these stops, still shows near where it was).
int nearestRadiusStop(int meters, [DistanceUnit? unit]) {
  final stops = radiusChoices(unit);
  var best = 0;
  for (var i = 1; i < stops.length; i++) {
    if ((stops[i] - meters).abs() < (stops[best] - meters).abs()) best = i;
  }
  return best;
}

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
