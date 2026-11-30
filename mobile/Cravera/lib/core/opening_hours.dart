/// The card's hours line, built only from Google's opening hours for the
/// place (TASK-UI-5: "Open until 11 PM", "Closes soon" under 45 minutes).
///
/// Every date and clock time here comes from the server, which works them
/// out with the place's own time zone (daylight saving included); the app
/// only compares moments and dates, so it never guesses a place's clock.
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
/// [closesLocal] is that moment on the place's clock ("2026-11-30T02:00").
/// [hoursDate] is the place's date when it was searched, [dayEndsAt] the
/// moment that date ends there, and [today] Google's line for that date.
/// After [dayEndsAt] the place is on the next date: the line is left out and
/// "tomorrow" counts from there. Without the clock time or the dates, no
/// clock time is promised. A closing time already past gives no line at all.
HoursLine? hoursLine({
  required DateTime now,
  DateTime? closesAt,
  String? closesLocal,
  String? hoursDate,
  DateTime? dayEndsAt,
  String? today,
  bool use24h = false,
}) {
  final searchedDay = hoursDate == null ? null : DateTime.tryParse('${hoursDate}T00:00:00Z');
  // Results live 15 minutes, so the place is on its searched date or the next.
  final placeDay = searchedDay == null || dayEndsAt == null
      ? null
      : now.isBefore(dayEndsAt)
          ? searchedDay
          : searchedDay.add(const Duration(days: 1));
  final todayLine = placeDay != null && placeDay == searchedDay ? today : null;
  if (closesAt == null) return (label: 'Open now', closesSoon: false, today: todayLine);
  final left = closesAt.difference(now);
  if (left <= Duration.zero) return null;
  final when = _closingWhen(closesLocal, placeDay, use24h);
  if (left <= closesSoonWithin) {
    return (label: when == null ? 'Closes soon' : 'Closes soon · $when', closesSoon: true, today: todayLine);
  }
  return (label: when == null ? 'Open now' : 'Open until $when', closesSoon: false, today: todayLine);
}

/// "11 PM", "2 AM tomorrow" or "Tue 2 AM" from the place's own clock time.
String? _closingWhen(String? closesLocal, DateTime? placeDay, bool use24h) {
  final close = closesLocal == null ? null : DateTime.tryParse('$closesLocal:00Z');
  if (close == null || placeDay == null) return null;
  final days = DateTime.utc(close.year, close.month, close.day).difference(placeDay).inDays;
  final time = formatWallClock(close.hour, close.minute, use24h: use24h);
  if (days < 0) return null;
  if (days == 0) return time;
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
