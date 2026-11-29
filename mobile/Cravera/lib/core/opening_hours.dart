/// The card's hours line, built only from Google's opening hours for the
/// place (TASK-UI-5: "Open until 11 PM", "Closes soon" under 45 minutes).
library;

/// Under this long before closing, the card says "Closes soon".
const closesSoonWithin = Duration(minutes: 45);

/// What the card shows about hours: a short [label], whether the place
/// [closesSoon], and Google's line for [today] (for example
/// "11:00 AM – 10:00 PM"), when known.
typedef HoursLine = ({String label, bool closesSoon, String? today});

/// The hours line for a place that Google says is open now.
///
/// [closesAt] is Google's next closing time; [utcOffsetMinutes] is the
/// place's own offset, so a place in another timezone shows its local time.
/// Without a closing time the label is just "Open now" (Google's data may
/// still say "Open 24 hours" in [today]). A closing time already past gives
/// no line at all: the search result is stale and the app refreshes it.
HoursLine? hoursLine({
  required DateTime now,
  DateTime? closesAt,
  int? utcOffsetMinutes,
  String? today,
  bool use24h = false,
}) {
  if (closesAt == null) return (label: 'Open now', closesSoon: false, today: today);
  final left = closesAt.difference(now);
  if (left <= Duration.zero) return null;
  final time = formatClock(closesAt, utcOffsetMinutes: utcOffsetMinutes, use24h: use24h);
  if (left <= closesSoonWithin) return (label: 'Closes soon · $time', closesSoon: true, today: today);
  return (label: 'Open until $time', closesSoon: false, today: today);
}

/// [moment] as a clock time at the place: "11 PM", "11:30 PM" or "23:30".
/// With no [utcOffsetMinutes], the phone's own timezone is used.
String formatClock(DateTime moment, {int? utcOffsetMinutes, bool use24h = false}) {
  final local = utcOffsetMinutes == null
      ? moment.toLocal()
      : moment.toUtc().add(Duration(minutes: utcOffsetMinutes));
  final h = local.hour;
  final m = local.minute.toString().padLeft(2, '0');
  if (use24h) return '${h.toString().padLeft(2, '0')}:$m';
  final h12 = h % 12 == 0 ? 12 : h % 12;
  final suffix = h < 12 ? 'AM' : 'PM';
  return local.minute == 0 ? '$h12 $suffix' : '$h12:$m $suffix';
}
