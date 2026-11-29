import 'package:cravera/core/opening_hours.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // 2026-06-01 20:00 UTC; a place at UTC-7 sees 13:00 local.
  final now = DateTime.utc(2026, 6, 1, 20);

  test('more than 45 minutes left: "Open until" in the place\'s own time', () {
    final line = hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 2, 6), utcOffsetMinutes: -420, today: '11:00 AM – 11:00 PM');
    expect(line?.label, 'Open until 11 PM');
    expect(line?.closesSoon, false);
    expect(line?.today, '11:00 AM – 11:00 PM');
  });

  test('45 minutes or less: "Closes soon" with the minutes', () {
    final line = hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 1, 20, 45), utcOffsetMinutes: -420);
    expect(line?.label, 'Closes soon · 1:45 PM');
    expect(line?.closesSoon, true);
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 1, 20, 46), utcOffsetMinutes: -420)?.closesSoon, false);
  });

  test('no closing time from Google: "Open now", with Google\'s line for today', () {
    final line = hoursLine(now: now, today: 'Open 24 hours');
    expect(line?.label, 'Open now');
    expect(line?.today, 'Open 24 hours');
  });

  test('a closing time already past shows nothing (the result is stale)', () {
    expect(hoursLine(now: now, closesAt: DateTime.utc(2026, 6, 1, 19)), isNull);
    expect(hoursLine(now: now, closesAt: now), isNull);
  });

  test('clock formats: 12-hour with and without minutes, 24-hour, midnight and noon', () {
    expect(formatClock(DateTime.utc(2026, 6, 1, 7), utcOffsetMinutes: 0), '7 AM');
    expect(formatClock(DateTime.utc(2026, 6, 1, 23, 30), utcOffsetMinutes: 0), '11:30 PM');
    expect(formatClock(DateTime.utc(2026, 6, 1, 0), utcOffsetMinutes: 0), '12 AM');
    expect(formatClock(DateTime.utc(2026, 6, 1, 12), utcOffsetMinutes: 0), '12 PM');
    expect(formatClock(DateTime.utc(2026, 6, 1, 23, 5), utcOffsetMinutes: 0, use24h: true), '23:05');
    // Half-hour offsets (India, UTC+5:30) land on the right local time.
    expect(formatClock(DateTime.utc(2026, 6, 1, 16, 30), utcOffsetMinutes: 330), '10 PM');
  });
}
