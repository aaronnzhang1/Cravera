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
/// [closesAt] is Google's next closing time; [utcOffsetMinutes] is the
/// place's own offset, so a place in another timezone shows its local time.
/// A closing time on a later day says so ("2 AM tomorrow", "Tue 2 AM").
/// [today] is Google's line for the place's day when it was searched at
/// [searchedAt]; after the place's midnight it is no longer today, so it is
/// left out. Without a closing time the label is just "Open now". A closing
/// time already past gives no line at all: the result is stale.
HoursLine? hoursLine({
  required DateTime now,
  DateTime? closesAt,
  int? utcOffsetMinutes,
  String? today,
  DateTime? searchedAt,
  bool use24h = false,
}) {
  final stillToday = searchedAt == null || _sameDay(placeTime(searchedAt, utcOffsetMinutes), placeTime(now, utcOffsetMinutes));
  final todayLine = stillToday ? today : null;
  if (closesAt == null) return (label: 'Open now', closesSoon: false, today: todayLine);
  final left = closesAt.difference(now);
  if (left <= Duration.zero) return null;
  final time = _closingWhen(closesAt, now, utcOffsetMinutes, use24h);
  if (left <= closesSoonWithin) return (label: 'Closes soon · $time', closesSoon: true, today: todayLine);
  return (label: 'Open until $time', closesSoon: false, today: todayLine);
}

/// [moment] as the place's wall-clock time (or the phone's, without an offset).
DateTime placeTime(DateTime moment, int? utcOffsetMinutes) =>
    utcOffsetMinutes == null ? moment.toLocal() : moment.toUtc().add(Duration(minutes: utcOffsetMinutes));

/// The next midnight at the place after [moment], as a real moment in time.
DateTime nextPlaceMidnight(DateTime moment, int? utcOffsetMinutes) {
  final local = placeTime(moment, utcOffsetMinutes);
  final toMidnight = DateTime.utc(local.year, local.month, local.day + 1)
      .difference(DateTime.utc(local.year, local.month, local.day, local.hour, local.minute, local.second, local.millisecond));
  return moment.add(toMidnight);
}

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

String _closingWhen(DateTime closesAt, DateTime now, int? offset, bool use24h) {
  final close = placeTime(closesAt, offset);
  final here = placeTime(now, offset);
  final days = DateTime.utc(close.year, close.month, close.day).difference(DateTime.utc(here.year, here.month, here.day)).inDays;
  final time = formatClock(closesAt, utcOffsetMinutes: offset, use24h: use24h);
  if (days <= 0) return time;
  if (days == 1) return '$time tomorrow';
  return '${_weekdays[close.weekday - 1]} $time';
}

/// [moment] as a clock time at the place: "11 PM", "11:30 PM" or "23:30".
/// With no [utcOffsetMinutes], the phone's own timezone is used.
String formatClock(DateTime moment, {int? utcOffsetMinutes, bool use24h = false}) {
  final local = placeTime(moment, utcOffsetMinutes);
  final h = local.hour;
  final m = local.minute.toString().padLeft(2, '0');
  if (use24h) return '${h.toString().padLeft(2, '0')}:$m';
  final h12 = h % 12 == 0 ? 12 : h % 12;
  final suffix = h < 12 ? 'AM' : 'PM';
  return local.minute == 0 ? '$h12 $suffix' : '$h12:$m $suffix';
}
