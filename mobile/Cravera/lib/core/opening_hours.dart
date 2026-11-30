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
/// moment that date ends there, and [today] Google's line for that date,
/// left out from [dayEndsAt] on. Without the clock time or the dates, no
/// clock time is promised. A closing time already past (by [now], the latest
/// the time can be) gives no line at all; "Closes soon" waits for
/// [earliestNow], the earliest it can be.
HoursLine? hoursLine({
  required DateTime now,
  DateTime? earliestNow,
  DateTime? closesAt,
  String? closesLocal,
  String? hoursDate,
  DateTime? dayEndsAt,
  String? today,
  bool use24h = false,
}) {
  final searchedDay = hoursDate == null ? null : DateTime.tryParse('${hoursDate}T00:00:00Z');
  final todayLine = searchedDay != null && dayEndsAt != null && now.isBefore(dayEndsAt) ? today : null;
  if (closesAt == null) return (label: 'Open now', closesSoon: false, today: todayLine);
  final left = closesAt.difference(now);
  if (left <= Duration.zero) return null;
  final when = _closingWhen(closesLocal, searchedDay, use24h);
  // "Closes soon" only when even the earliest the time can be is that close:
  // a clock running ahead must not announce it early.
  if ((earliestNow == null ? left : closesAt.difference(earliestNow)) <= closesSoonWithin) {
    return (label: when == null ? 'Closes soon' : 'Closes soon · $when', closesSoon: true, today: todayLine);
  }
  return (label: when == null ? 'Open now' : 'Open until $when', closesSoon: false, today: todayLine);
}

/// "11 PM" when it closes on the date it was searched, else "Tue 2 AM".
///
/// Judged against the searched date, never the current time: a weekday is
/// true whatever the clock says, while "tomorrow" would turn false at the
/// place's midnight, which no phone can time exactly. A same-date closing
/// can't outlive that midnight (the pick expires at closing first).
String? _closingWhen(String? closesLocal, DateTime? searchedDay, bool use24h) {
  final close = closesLocal == null ? null : DateTime.tryParse('$closesLocal:00Z');
  if (close == null || searchedDay == null) return null;
  final days = DateTime.utc(close.year, close.month, close.day).difference(searchedDay).inDays;
  if (days < 0) return null;
  final time = formatWallClock(close.hour, close.minute, use24h: use24h);
  return days == 0 ? time : '${_weekdays[close.weekday - 1]} $time';
}

/// A wall-clock time: "11 PM", "11:30 PM" or "23:30".
String formatWallClock(int hour, int minute, {bool use24h = false}) {
  final m = minute.toString().padLeft(2, '0');
  if (use24h) return '${hour.toString().padLeft(2, '0')}:$m';
  final h12 = hour % 12 == 0 ? 12 : hour % 12;
  final suffix = hour < 12 ? 'AM' : 'PM';
  return minute == 0 ? '$h12 $suffix' : '$h12:$m $suffix';
}
