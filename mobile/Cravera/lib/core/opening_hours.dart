/// The card's hours line, built only from Google's opening hours for the
/// place (TASK-UI-5: "Open until 11 PM", "Closes soon" under 45 minutes).
library;

/// Under this long before closing, the card says "Closes soon".
const closesSoonWithin = Duration(minutes: 45);

/// What the card shows about hours: a short [label], whether the place
/// [closesSoon], and Google's line for [today] (for example
/// "11:00 AM – 10:00 PM"), when known.
typedef HoursLine = ({String label, bool closesSoon, String? today});

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// The hours line for a place that Google says is open now.
///
/// [closesAt] is Google's next closing time (when the pick expires);
/// [closesLocal] is the same moment on the place's own clock
/// ("2026-11-30T02:00"), worked out by the server from the place's time
/// zone, so a daylight-saving change can't shift it. Without it the label
/// gives no clock time. A closing on a later day says so ("2 AM tomorrow",
/// "Tue 2 AM").
///
/// [today] is Google's line for the place's date [hoursDate]; once the
/// place's date is past it (by [utcOffsetMinutes]), it is left out.
/// A closing time already past gives no line at all: the result is stale.
HoursLine? hoursLine({
  required DateTime now,
  DateTime? closesAt,
  String? closesLocal,
  String? hoursDate,
  String? today,
  int? utcOffsetMinutes,
  bool use24h = false,
}) {
  final placeToday = _date(placeTime(now, utcOffsetMinutes));
  final todayLine = hoursDate != null && hoursDate == placeToday ? today : null;
  if (closesAt == null) return (label: 'Open now', closesSoon: false, today: todayLine);
  final left = closesAt.difference(now);
  if (left <= Duration.zero) return null;
  final when = _closingWhen(closesLocal, placeToday, use24h);
  if (left <= closesSoonWithin) {
    return (label: when == null ? 'Closes soon' : 'Closes soon · $when', closesSoon: true, today: todayLine);
  }
  return (label: when == null ? 'Open now' : 'Open until $when', closesSoon: false, today: todayLine);
}

/// [moment] as the place's wall-clock time by its current offset (or the
/// phone's, without one). Used for the date only.
DateTime placeTime(DateTime moment, int? utcOffsetMinutes) =>
    utcOffsetMinutes == null ? moment.toLocal() : moment.toUtc().add(Duration(minutes: utcOffsetMinutes));

/// The moment the place's date [hoursDate] ends (its next midnight), by its
/// current offset; null if either is unknown.
DateTime? endOfPlaceDate(String? hoursDate, int? utcOffsetMinutes) {
  final d = hoursDate == null ? null : DateTime.tryParse('${hoursDate}T00:00:00Z');
  if (d == null || utcOffsetMinutes == null) return null;
  return d.add(const Duration(days: 1)).subtract(Duration(minutes: utcOffsetMinutes));
}

String _date(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// "11 PM", "2 AM tomorrow" or "Tue 2 AM" from the place's own clock time.
String? _closingWhen(String? closesLocal, String placeToday, bool use24h) {
  final close = closesLocal == null ? null : DateTime.tryParse('$closesLocal:00Z');
  final today = DateTime.tryParse('${placeToday}T00:00:00Z');
  if (close == null || today == null) return null;
  final days = DateTime.utc(close.year, close.month, close.day).difference(today).inDays;
  final time = formatWallClock(close.hour, close.minute, use24h: use24h);
  if (days <= 0) return time;
  if (days == 1) return '$time tomorrow';
  return '${_weekdays[close.weekday - 1]} $time';
}

/// A wall-clock time: "11 PM", "11:30 PM" or "23:30".
String formatWallClock(int hour, int minute, {bool use24h = false}) {
  final m = minute.toString().padLeft(2, '0');
  if (use24h) return '${hour.toString().padLeft(2, '0')}:$m';
  final h12 = hour % 12 == 0 ? 12 : hour % 12;
  final suffix = hour < 12 ? 'AM' : 'PM';
  return minute == 0 ? '$h12 $suffix' : '$h12:$m $suffix';
}
